import Foundation

/// Who produced a message.
public enum ChatRole: String, Codable, Sendable {
  case system
  case user
  case assistant
}

/// Where a message is in its lifecycle. `failed` and `stopped` keep their partial text.
public enum MessageStatus: String, Codable, Sendable {
  case pending
  case streaming
  case complete
  case failed
  case stopped

  public var isTerminal: Bool {
    self == .complete || self == .failed || self == .stopped
  }

  public var canRetry: Bool {
    self == .failed || self == .stopped
  }
}

/// Token accounting reported by the gateway, when it reports one.
public struct TokenUsage: Codable, Sendable, Hashable {
  public var promptTokens: Int
  public var completionTokens: Int
  public var totalTokens: Int

  public init(promptTokens: Int, completionTokens: Int, totalTokens: Int) {
    self.promptTokens = promptTokens
    self.completionTokens = completionTokens
    self.totalTokens = totalTokens
  }
}

/// An image already downscaled and stripped of metadata by `ImagePreprocessor`.
/// Stored as base64 JPEG so it can travel to the watch through WatchConnectivity
/// and to the gateway through a `data:` URL without another conversion step.
public struct ChatAttachment: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var mimeType: String
  public var base64: String
  public var pixelWidth: Int
  public var pixelHeight: Int
  public var byteCount: Int

  public init(
    id: UUID = UUID(),
    mimeType: String = "image/jpeg",
    base64: String,
    pixelWidth: Int,
    pixelHeight: Int,
    byteCount: Int
  ) {
    self.id = id
    self.mimeType = mimeType
    self.base64 = base64
    self.pixelWidth = pixelWidth
    self.pixelHeight = pixelHeight
    self.byteCount = byteCount
  }

  public var dataURL: String {
    "data:\(mimeType);base64,\(base64)"
  }

  public var data: Data? {
    Data(base64Encoded: base64)
  }
}

/// A text or PDF document whose text was extracted locally and attached to a message.
public struct ChatFileAttachment: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var filename: String
  public var extractedText: String
  public var byteCount: Int

  public init(id: UUID = UUID(), filename: String, extractedText: String, byteCount: Int) {
    self.id = id
    self.filename = filename
    self.extractedText = extractedText
    self.byteCount = byteCount
  }
}

/// One chat message, shared by the iOS app, the watch app, and the sync envelope.
public struct ChatMessage: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var role: ChatRole
  public var text: String
  public var createdAt: Date
  public var updatedAt: Date
  public var version: Int
  public var status: MessageStatus
  public var attachments: [ChatAttachment]
  public var fileAttachments: [ChatFileAttachment]
  public var sources: [SearchSource]
  public var failureMessage: String?
  public var gatewayID: UUID?
  public var model: String?
  public var usage: TokenUsage?
  public var reasoning: String?
  public var reasoningDuration: Double?

  public init(
    id: UUID = UUID(),
    role: ChatRole,
    text: String,
    createdAt: Date = Date(),
    updatedAt: Date? = nil,
    version: Int = 0,
    status: MessageStatus = .complete,
    attachments: [ChatAttachment] = [],
    fileAttachments: [ChatFileAttachment] = [],
    sources: [SearchSource] = [],
    failureMessage: String? = nil,
    gatewayID: UUID? = nil,
    model: String? = nil,
    usage: TokenUsage? = nil,
    reasoning: String? = nil,
    reasoningDuration: Double? = nil
  ) {
    self.id = id
    self.role = role
    self.text = text
    self.createdAt = createdAt
    self.updatedAt = updatedAt ?? createdAt
    self.version = version
    self.status = status
    self.attachments = attachments
    self.fileAttachments = fileAttachments
    self.sources = sources
    self.failureMessage = failureMessage
    self.gatewayID = gatewayID
    self.model = model
    self.usage = usage
    self.reasoning = reasoning
    self.reasoningDuration = reasoningDuration
  }

  private enum CodingKeys: String, CodingKey {
    case id, role, text, createdAt, updatedAt, version, status, attachments
    case fileAttachments, sources, failureMessage, gatewayID, model, usage
    case reasoning, reasoningDuration
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.id = try container.decode(UUID.self, forKey: .id)
    self.role = try container.decode(ChatRole.self, forKey: .role)
    self.text = try container.decode(String.self, forKey: .text)
    self.createdAt = try container.decode(Date.self, forKey: .createdAt)
    self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? self.createdAt
    self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 0
    self.status = try container.decode(MessageStatus.self, forKey: .status)
    self.attachments = try container.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
    self.fileAttachments = try container.decodeIfPresent([ChatFileAttachment].self, forKey: .fileAttachments) ?? []
    self.sources = try container.decodeIfPresent([SearchSource].self, forKey: .sources) ?? []
    self.failureMessage = try container.decodeIfPresent(String.self, forKey: .failureMessage)
    self.gatewayID = try container.decodeIfPresent(UUID.self, forKey: .gatewayID)
    self.model = try container.decodeIfPresent(String.self, forKey: .model)
    self.usage = try container.decodeIfPresent(TokenUsage.self, forKey: .usage)
    self.reasoning = try container.decodeIfPresent(String.self, forKey: .reasoning)
    self.reasoningDuration = try container.decodeIfPresent(Double.self, forKey: .reasoningDuration)
  }

  /// Increments version and refreshes `updatedAt` whenever text or status changes.
  public mutating func bumpVersion(at date: Date = Date()) {
    version += 1
    updatedAt = date
  }

  /// Conflict resolution for phone ↔ watch sync: higher version wins; on equal version,
  /// the newer `updatedAt` wins; on exact tie, a terminal status wins.
  public static func shouldReplace(existing: ChatMessage, with incoming: ChatMessage) -> Bool {
    if incoming.version != existing.version {
      return incoming.version > existing.version
    }
    if incoming.updatedAt != existing.updatedAt {
      return incoming.updatedAt > existing.updatedAt
    }
    if incoming.status.isTerminal && !existing.status.isTerminal {
      return true
    }
    return incoming.text.count > existing.text.count
  }

  public var isEmptyAssistant: Bool {
    role == .assistant && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// Text sent to the model: user text plus extracted file contents and a short note
  /// about attached images so text-only models still answer something sensible.
  public func wireText() -> String {
    var parts: [String] = []
    if !text.isEmpty {
      parts.append(text)
    }
    for file in fileAttachments {
      let body = String(file.extractedText.prefix(16_000))
      parts.append("[Файл: \(file.filename)]\n\(body)")
    }
    if !attachments.isEmpty {
      let count = attachments.count
      let note = count == 1 ? "[1 image attached]" : "[\(count) images attached]"
      parts.append(note)
    }
    return parts.joined(separator: "\n\n")
  }
}

/// Watch-relevant preferences synced between iPhone and Apple Watch.
/// Latest `updatedAt` wins on either device.
public struct WatchPreferences: Codable, Sendable, Equatable {
  public var textSizeStep: Int
  public var hapticsEnabled: Bool
  public var dictationLocale: String
  public var autoSendAfterDictation: Bool
  public var aodLastAnswerOnly: Bool
  public var accentPresetRaw: String
  public var useSerifForAnswers: Bool
  public var conciseWatchAnswers: Bool
  public var webSearchEnabled: Bool
  public var activePresetID: UUID?
  public var thinkingStyleRaw: String
  public var updatedAt: Date

  public init(
    textSizeStep: Int = 0,
    hapticsEnabled: Bool = true,
    dictationLocale: String = "ru-RU",
    autoSendAfterDictation: Bool = true,
    aodLastAnswerOnly: Bool = true,
    accentPresetRaw: String = "terracotta",
    useSerifForAnswers: Bool = false,
    conciseWatchAnswers: Bool = true,
    webSearchEnabled: Bool = false,
    activePresetID: UUID? = nil,
    thinkingStyleRaw: String = ThinkingAnimationStyle.claudeSpark.rawValue,
    updatedAt: Date = Date.distantPast
  ) {
    self.textSizeStep = textSizeStep
    self.hapticsEnabled = hapticsEnabled
    self.dictationLocale = dictationLocale
    self.autoSendAfterDictation = autoSendAfterDictation
    self.aodLastAnswerOnly = aodLastAnswerOnly
    self.accentPresetRaw = accentPresetRaw
    self.useSerifForAnswers = useSerifForAnswers
    self.conciseWatchAnswers = conciseWatchAnswers
    self.webSearchEnabled = webSearchEnabled
    self.activePresetID = activePresetID
    self.thinkingStyleRaw = thinkingStyleRaw
    self.updatedAt = updatedAt
  }

  private enum CodingKeys: String, CodingKey {
    case textSizeStep, hapticsEnabled, dictationLocale, autoSendAfterDictation
    case aodLastAnswerOnly, accentPresetRaw, useSerifForAnswers
    case conciseWatchAnswers, webSearchEnabled, activePresetID, thinkingStyleRaw, updatedAt
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    textSizeStep = try c.decodeIfPresent(Int.self, forKey: .textSizeStep) ?? 0
    hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? true
    dictationLocale = try c.decodeIfPresent(String.self, forKey: .dictationLocale) ?? "ru-RU"
    autoSendAfterDictation = try c.decodeIfPresent(Bool.self, forKey: .autoSendAfterDictation) ?? true
    aodLastAnswerOnly = try c.decodeIfPresent(Bool.self, forKey: .aodLastAnswerOnly) ?? true
    accentPresetRaw = try c.decodeIfPresent(String.self, forKey: .accentPresetRaw) ?? "terracotta"
    useSerifForAnswers = try c.decodeIfPresent(Bool.self, forKey: .useSerifForAnswers) ?? false
    conciseWatchAnswers = try c.decodeIfPresent(Bool.self, forKey: .conciseWatchAnswers) ?? true
    webSearchEnabled = try c.decodeIfPresent(Bool.self, forKey: .webSearchEnabled) ?? false
    activePresetID = try c.decodeIfPresent(UUID.self, forKey: .activePresetID)
    thinkingStyleRaw = try c.decodeIfPresent(String.self, forKey: .thinkingStyleRaw) ?? ThinkingAnimationStyle.claudeSpark.rawValue
    updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date.distantPast
  }
}

/// A conversation as transferred to the watch: flat, ordered, Codable.
public struct ConversationSnapshot: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var title: String
  public var updatedAt: Date
  public var messages: [ChatMessage]

  public init(id: UUID, title: String, updatedAt: Date, messages: [ChatMessage]) {
    self.id = id
    self.title = title
    self.updatedAt = updatedAt
    self.messages = messages
  }

  public var lastAssistantText: String? {
    messages.last(where: { $0.role == .assistant })?.text
  }
}

/// A row in the iOS conversation list.
public struct ConversationSummary: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var title: String
  public var updatedAt: Date
  public var preview: String

  public init(id: UUID, title: String, updatedAt: Date, preview: String) {
    self.id = id
    self.title = title
    self.updatedAt = updatedAt
    self.preview = preview
  }
}
