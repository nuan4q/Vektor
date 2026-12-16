import Foundation
import SwiftData
import VektorCore

/// A conversation as stored by SwiftData.
@Model
final class ConversationRecord {
  @Attribute(.unique) var id: UUID
  var title: String
  var updatedAt: Date
  var createdAt: Date
  var isPinned: Bool = false

  @Relationship(deleteRule: .cascade, inverse: \MessageRecord.conversation)
  var messages: [MessageRecord]

  init(
    id: UUID = UUID(),
    title: String,
    createdAt: Date = Date(),
    updatedAt: Date = Date(),
    isPinned: Bool = false
  ) {
    self.id = id
    self.title = title
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.isPinned = isPinned
    self.messages = []
  }

  /// Title from the first user message, trimmed to a list-friendly length.
  static func derivedTitle(from text: String) -> String {
    let cleaned = text
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty else { return "Новый чат" }
    return String(cleaned.prefix(40))
  }

  static func isDefaultTitle(_ title: String) -> Bool {
    title == "New chat" || title == "Новый чат" || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

/// One message as stored by SwiftData. Images are a JSON blob so the store stays flat.
@Model
final class MessageRecord {
  @Attribute(.unique) var id: UUID
  var roleRaw: String
  var text: String
  var createdAt: Date
  var updatedAt: Date = Date()
  var version: Int = 0
  var statusRaw: String
  var failureMessage: String?
  var gatewayID: UUID?
  var model: String?
  var attachmentsBlob: Data?
  var fileAttachmentsBlob: Data?
  var sourcesBlob: Data?
  var reasoning: String?
  var reasoningDuration: Double?
  var conversation: ConversationRecord?

  init(
    id: UUID = UUID(),
    roleRaw: String,
    text: String,
    createdAt: Date = Date(),
    updatedAt: Date? = nil,
    version: Int = 0,
    statusRaw: String,
    failureMessage: String? = nil,
    gatewayID: UUID? = nil,
    model: String? = nil,
    attachmentsBlob: Data? = nil,
    fileAttachmentsBlob: Data? = nil,
    sourcesBlob: Data? = nil,
    reasoning: String? = nil,
    reasoningDuration: Double? = nil
  ) {
    self.id = id
    self.roleRaw = roleRaw
    self.text = text
    self.createdAt = createdAt
    self.updatedAt = updatedAt ?? createdAt
    self.version = version
    self.statusRaw = statusRaw
    self.failureMessage = failureMessage
    self.gatewayID = gatewayID
    self.model = model
    self.attachmentsBlob = attachmentsBlob
    self.fileAttachmentsBlob = fileAttachmentsBlob
    self.sourcesBlob = sourcesBlob
    self.reasoning = reasoning
    self.reasoningDuration = reasoningDuration
  }
}
