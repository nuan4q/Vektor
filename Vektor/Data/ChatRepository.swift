import Foundation
import SwiftData
import VektorCore

/// Converts between the SwiftData store and the shared `ChatMessage` model the network
/// and watch layers use. Keeping the conversion in one place means the wire types never
/// depend on SwiftData.
@MainActor
struct ChatRepository {
  let context: ModelContext

  // MARK: - Reads

  func conversations() -> [ConversationRecord] {
    let descriptor = FetchDescriptor<ConversationRecord>(
      sortBy: [SortDescriptor(\ConversationRecord.updatedAt, order: .reverse)]
    )
    return (try? context.fetch(descriptor)) ?? []
  }

  func conversation(id: UUID) -> ConversationRecord? {
    var descriptor = FetchDescriptor<ConversationRecord>(predicate: #Predicate { $0.id == id })
    descriptor.fetchLimit = 1
    return (try? context.fetch(descriptor))?.first
  }

  func messages(in conversation: ConversationRecord) -> [ChatMessage] {
    conversation.messages
      .sorted { $0.createdAt < $1.createdAt }
      .map(Self.message(from:))
  }

  func summaries() -> [ConversationSummary] {
    conversations().map { record in
      let lastAssistant = record.messages
        .filter { $0.roleRaw == ChatRole.assistant.rawValue }
        .max(by: { $0.createdAt < $1.createdAt })
      let preview = lastAssistant?.text ?? ""
      return ConversationSummary(
        id: record.id,
        title: record.title,
        updatedAt: record.updatedAt,
        preview: String(preview.replacingOccurrences(of: "\n", with: " ").prefix(120))
      )
    }
  }

  func snapshot(of conversation: ConversationRecord) -> ConversationSnapshot {
    ConversationSnapshot(
      id: conversation.id,
      title: conversation.title,
      updatedAt: conversation.updatedAt,
      messages: messages(in: conversation)
    )
  }

  // MARK: - Writes

  @discardableResult
  func createConversation(id: UUID = UUID(), title: String = "Новый чат") -> ConversationRecord {
    let record = ConversationRecord(id: id, title: title)
    context.insert(record)
    save()
    return record
  }

  func append(_ message: ChatMessage, to conversation: ConversationRecord) {
    let record = makeRecord(from: message)
    context.insert(record)
    record.conversation = conversation
    conversation.updatedAt = max(conversation.updatedAt, message.updatedAt)

    if ConversationRecord.isDefaultTitle(conversation.title), message.role == .user {
      conversation.title = ConversationRecord.derivedTitle(from: message.text)
    }
    save()
  }

  func update(_ message: ChatMessage) {
    guard let record = record(id: message.id) else { return }
    record.text = message.text
    record.updatedAt = message.updatedAt
    record.version = message.version
    record.statusRaw = message.status.rawValue
    record.failureMessage = message.failureMessage
    record.gatewayID = message.gatewayID
    record.model = message.model
    record.attachmentsBlob = try? JSONEncoder().encode(message.attachments)
    record.fileAttachmentsBlob = try? JSONEncoder().encode(message.fileAttachments)
    record.sourcesBlob = try? JSONEncoder().encode(message.sources)
    record.reasoning = message.reasoning
    record.reasoningDuration = message.reasoningDuration
    if let conv = record.conversation {
      conv.updatedAt = max(conv.updatedAt, message.updatedAt)
    }
    save()
  }

  /// Creates a new branched conversation containing a copy of messages from `source`
  /// up to and including `messageID`.
  @discardableResult
  func forkConversation(from source: ConversationRecord, upTo messageID: UUID) -> ConversationRecord {
    let sorted = source.messages.sorted { $0.createdAt < $1.createdAt }
    let slice: [MessageRecord]
    if let idx = sorted.firstIndex(where: { $0.id == messageID }) {
      slice = Array(sorted.prefix(through: idx))
    } else {
      slice = sorted
    }

    let baseTitle = source.title.hasSuffix(" (ветка)") ? source.title : "\(source.title) (ветка)"
    let branch = ConversationRecord(title: baseTitle)
    context.insert(branch)

    for original in slice {
      let msg = Self.message(from: original)
      var cloned = msg
      cloned.id = UUID()
      let record = makeRecord(from: cloned)
      context.insert(record)
      record.conversation = branch
    }
    branch.updatedAt = Date()
    save()
    return branch
  }

  /// Removes all messages strictly after `messageID` (used when editing a user message and regenerating).
  func truncateAfter(_ messageID: UUID, in conversation: ConversationRecord) {
    let sorted = conversation.messages.sorted { $0.createdAt < $1.createdAt }
    guard let idx = sorted.firstIndex(where: { $0.id == messageID }) else { return }
    let toRemove = sorted.dropFirst(idx + 1)
    for rec in toRemove {
      context.delete(rec)
    }
    save()
  }

  func rename(_ conversation: ConversationRecord, title: String) {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    conversation.title = trimmed
    save()
  }

  func togglePin(_ conversation: ConversationRecord) {
    conversation.isPinned.toggle()
    save()
  }

  func delete(_ message: ChatMessage) {
    guard let record = record(id: message.id) else { return }
    context.delete(record)
    save()
  }

  func delete(_ conversation: ConversationRecord) {
    context.delete(conversation)
    save()
  }

  /// Deletion requested by the watch. Messages cascade with the conversation.
  func deleteConversation(id: UUID) {
    guard let record = conversation(id: id) else { return }
    context.delete(record)
    save()
  }

  /// "Delete all chats" clears the store.
  func deleteAllConversations() {
    for record in conversations() {
      context.delete(record)
    }
    save()
  }

  /// At app launch, any message still marked `.streaming` was interrupted by termination.
  /// Convert those to `.stopped` so no chat spins forever.
  func recoverInterruptedStreams() {
    let streamingRaw = MessageStatus.streaming.rawValue
    let descriptor = FetchDescriptor<MessageRecord>(
      predicate: #Predicate { $0.statusRaw == streamingRaw }
    )
    guard let stuck = try? context.fetch(descriptor), !stuck.isEmpty else { return }
    let now = Date()
    for record in stuck {
      record.statusRaw = MessageStatus.stopped.rawValue
      record.version += 1
      record.updatedAt = now
    }
    save()
  }

  /// Removes non-pinned conversations whose last update is older than `days` days.
  @discardableResult
  func deleteConversationsOlderThan(days: Int) -> [UUID] {
    guard days > 0 else { return [] }
    guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return [] }
    var removed: [UUID] = []
    for record in conversations() where !record.isPinned && record.updatedAt < cutoff {
      removed.append(record.id)
      context.delete(record)
    }
    if !removed.isEmpty {
      save()
    }
    return removed
  }

  // MARK: - Export & Import

  func exportMarkdown(of conversation: ConversationRecord) -> String {
    var lines: [String] = ["# \(conversation.title)", ""]
    for msg in messages(in: conversation) {
      let speaker = msg.role == .user ? "Вы" : (msg.model ?? "Vektor")
      lines.append("## \(speaker)")
      lines.append("")
      lines.append(msg.text)
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }

  func exportAllJSON() throws -> Data {
    let snapshots = conversations().map(snapshot(of:))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return try encoder.encode(snapshots)
  }

  func exportAllMarkdown() -> String {
    conversations()
      .map(exportMarkdown(of:))
      .joined(separator: "\n---\n\n")
  }

  @discardableResult
  func importJSON(_ data: Data) throws -> Int {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let snapshots = try decoder.decode([ConversationSnapshot].self, from: data)
    for snap in snapshots {
      apply(snapshot: snap)
    }
    return snapshots.count
  }

  // MARK: - Watch-originated writes

  /// Merges a watch conversation into SwiftData without dropping messages the phone
  /// already has, using `ChatMessage.shouldReplace` for conflict resolution.
  func apply(snapshot: ConversationSnapshot) {
    let conversation: ConversationRecord
    if let existing = self.conversation(id: snapshot.id) {
      conversation = existing
    } else {
      let created = snapshot.messages.first?.createdAt ?? snapshot.updatedAt
      let record = ConversationRecord(
        id: snapshot.id,
        title: snapshot.title,
        createdAt: created,
        updatedAt: snapshot.updatedAt
      )
      context.insert(record)
      conversation = record
    }

    if !ConversationRecord.isDefaultTitle(snapshot.title) {
      conversation.title = snapshot.title
    }

    var known = Dictionary(uniqueKeysWithValues: conversation.messages.map { ($0.id, $0) })
    for message in snapshot.messages {
      if let record = known[message.id] {
        let existing = Self.message(from: record)
        if ChatMessage.shouldReplace(existing: existing, with: message) {
          apply(message, to: record)
        }
      } else {
        let record = makeRecord(from: message)
        context.insert(record)
        record.conversation = conversation
        known[message.id] = record
      }
    }

    let maxMessageDate = conversation.messages.map(\.updatedAt).max()
    conversation.updatedAt = max(conversation.updatedAt, maxMessageDate ?? snapshot.updatedAt)
    save()
  }

  /// Inserts or updates one message that originated on the watch.
  @discardableResult
  func apply(message: ChatMessage, conversationID: UUID) -> ConversationRecord? {
    let conversation: ConversationRecord
    if let existing = self.conversation(id: conversationID) {
      conversation = existing
    } else {
      let title = message.role == .user ? ConversationRecord.derivedTitle(from: message.text) : "Чат"
      let record = ConversationRecord(
        id: conversationID,
        title: title,
        createdAt: message.createdAt,
        updatedAt: message.updatedAt
      )
      context.insert(record)
      conversation = record
    }

    if let record = record(id: message.id) {
      let existing = Self.message(from: record)
      if ChatMessage.shouldReplace(existing: existing, with: message) {
        apply(message, to: record)
      }
    } else {
      let record = makeRecord(from: message)
      context.insert(record)
      record.conversation = conversation
      if ConversationRecord.isDefaultTitle(conversation.title), message.role == .user {
        conversation.title = ConversationRecord.derivedTitle(from: message.text)
      }
    }
    conversation.updatedAt = max(conversation.updatedAt, message.updatedAt)
    save()
    return conversation
  }

  private func makeRecord(from message: ChatMessage) -> MessageRecord {
    MessageRecord(
      id: message.id,
      roleRaw: message.role.rawValue,
      text: message.text,
      createdAt: message.createdAt,
      updatedAt: message.updatedAt,
      version: message.version,
      statusRaw: message.status.rawValue,
      failureMessage: message.failureMessage,
      gatewayID: message.gatewayID,
      model: message.model,
      attachmentsBlob: try? JSONEncoder().encode(message.attachments),
      fileAttachmentsBlob: try? JSONEncoder().encode(message.fileAttachments),
      sourcesBlob: try? JSONEncoder().encode(message.sources),
      reasoning: message.reasoning,
      reasoningDuration: message.reasoningDuration
    )
  }

  private func apply(_ message: ChatMessage, to record: MessageRecord) {
    record.text = message.text
    record.updatedAt = message.updatedAt
    record.version = message.version
    record.statusRaw = message.status.rawValue
    record.failureMessage = message.failureMessage
    record.gatewayID = message.gatewayID
    record.model = message.model
    record.attachmentsBlob = try? JSONEncoder().encode(message.attachments)
    record.fileAttachmentsBlob = try? JSONEncoder().encode(message.fileAttachments)
    record.sourcesBlob = try? JSONEncoder().encode(message.sources)
    record.reasoning = message.reasoning
    record.reasoningDuration = message.reasoningDuration
  }

  func record(id: UUID) -> MessageRecord? {
    var descriptor = FetchDescriptor<MessageRecord>(predicate: #Predicate { $0.id == id })
    descriptor.fetchLimit = 1
    return (try? context.fetch(descriptor))?.first
  }

  func save() {
    guard context.hasChanges else { return }
    do {
      try context.save()
    } catch {
      VLog.error("SwiftData save failed: \(error.localizedDescription)")
    }
  }

  // MARK: - Conversion

  static func message(from record: MessageRecord) -> ChatMessage {
    let attachments: [ChatAttachment]
    if let blob = record.attachmentsBlob,
       let decoded = try? JSONDecoder().decode([ChatAttachment].self, from: blob) {
      attachments = decoded
    } else {
      attachments = []
    }
    let fileAttachments: [ChatFileAttachment]
    if let blob = record.fileAttachmentsBlob,
       let decoded = try? JSONDecoder().decode([ChatFileAttachment].self, from: blob) {
      fileAttachments = decoded
    } else {
      fileAttachments = []
    }
    let sources: [SearchSource]
    if let blob = record.sourcesBlob,
       let decoded = try? JSONDecoder().decode([SearchSource].self, from: blob) {
      sources = decoded
    } else {
      sources = []
    }
    return ChatMessage(
      id: record.id,
      role: ChatRole(rawValue: record.roleRaw) ?? .assistant,
      text: record.text,
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      version: record.version,
      status: MessageStatus(rawValue: record.statusRaw) ?? .complete,
      attachments: attachments,
      fileAttachments: fileAttachments,
      sources: sources,
      failureMessage: record.failureMessage,
      gatewayID: record.gatewayID,
      model: record.model,
      reasoning: record.reasoning,
      reasoningDuration: record.reasoningDuration
    )
  }
}
