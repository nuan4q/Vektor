import Foundation

/// Messages exchanged between iPhone and Apple Watch.
///
/// A small, explicit vocabulary instead of shipping whole objects: the watch only needs
/// settings, a conversation snapshot, and incremental message updates.
public enum SyncEnvelope: Sendable, Equatable {
  public static let currentSchemaVersion = 2

  /// Full gateway list, token-free.
  case gateways([GatewayConfig])
  /// A single gateway token, sent only when the user enabled watch access.
  case token(gatewayID: UUID, token: String)
  /// Revoke one gateway token (or all tokens when `gatewayID == nil`) on the watch.
  case revokeToken(gatewayID: UUID?)
  /// Selected gateway for the watch.
  case activeGateway(UUID)
  /// Whole conversation, used when the watch opens a thread for the first time.
  case snapshot(ConversationSnapshot)
  /// Conversation list metadata.
  case index([ConversationSummary])
  /// One message appended or changed, including streaming updates.
  case message(conversationID: UUID, message: ChatMessage)
  /// The watch asks the phone for a refresh.
  case requestRefresh
  /// The watch changed a setting the phone should adopt.
  case adoptedActiveGateway(UUID)
  /// The watch picked another model for one gateway; the phone adopts it so both
  /// devices keep the same "one model per provider" choice.
  case adoptedModel(gatewayID: UUID, model: String)
  /// The watch opened a chat that it only knows as an index row and needs the full
  /// transcript.
  case requestConversation(UUID)
  /// A chat was deleted on the watch or phone.
  case deletedConversation(UUID)
  /// All chats were deleted on the watch or phone.
  case deletedAllConversations
  /// Synced watch-relevant preferences (latest `updatedAt` wins).
  case watchPreferences(WatchPreferences)
  /// Watch asks iPhone to transcribe a recorded audio clip via Apple Speech (supports ru-RU).
  case speechRelayRequest(requestID: UUID, audio: Data, locale: String)
  /// iPhone returns the transcription result (or error message) to the watch.
  case speechRelayReply(requestID: UUID, text: String?, errorMessage: String?)
  /// Synced assistant presets (built-in + custom).
  case presets([AssistantPreset])
  /// Tavily API key synced to watch when watch access is enabled (nil = revoke).
  case tavilyKey(String?)

  public var kindIdentifier: String {
    switch self {
    case .gateways: return "gateways"
    case .token: return "token"
    case .revokeToken: return "revokeToken"
    case .activeGateway: return "activeGateway"
    case .snapshot: return "snapshot"
    case .index: return "index"
    case .message: return "message"
    case .requestRefresh: return "requestRefresh"
    case .adoptedActiveGateway: return "adoptedActiveGateway"
    case .adoptedModel: return "adoptedModel"
    case .requestConversation: return "requestConversation"
    case .deletedConversation: return "deletedConversation"
    case .deletedAllConversations: return "deletedAllConversations"
    case .watchPreferences: return "watchPreferences"
    case .speechRelayRequest: return "speechRelayRequest"
    case .speechRelayReply: return "speechRelayReply"
    case .presets: return "presets"
    case .tavilyKey: return "tavilyKey"
    }
  }
}

extension SyncEnvelope: Codable {
  private enum CodingKeys: String, CodingKey {
    case schemaVersion
    case kind
    case gateways
    case gatewayID
    case token
    case snapshot
    case index
    case conversationID
    case message
    case model
    case watchPreferences
    case requestID
    case audio
    case locale
    case text
    case errorMessage
    case presets
    case tavilyKey
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(Self.currentSchemaVersion, forKey: .schemaVersion)
    try container.encode(kindIdentifier, forKey: .kind)

    switch self {
    case .gateways(let list):
      try container.encode(list, forKey: .gateways)
    case .token(let gatewayID, let token):
      try container.encode(gatewayID, forKey: .gatewayID)
      try container.encode(token, forKey: .token)
    case .revokeToken(let gatewayID):
      try container.encodeIfPresent(gatewayID, forKey: .gatewayID)
    case .activeGateway(let id):
      try container.encode(id, forKey: .gatewayID)
    case .snapshot(let snapshot):
      try container.encode(snapshot, forKey: .snapshot)
    case .index(let summaries):
      try container.encode(summaries, forKey: .index)
    case .message(let conversationID, let message):
      try container.encode(conversationID, forKey: .conversationID)
      try container.encode(message, forKey: .message)
    case .requestRefresh, .deletedAllConversations:
      break
    case .adoptedActiveGateway(let id):
      try container.encode(id, forKey: .gatewayID)
    case .adoptedModel(let gatewayID, let model):
      try container.encode(gatewayID, forKey: .gatewayID)
      try container.encode(model, forKey: .model)
    case .requestConversation(let id), .deletedConversation(let id):
      try container.encode(id, forKey: .conversationID)
    case .watchPreferences(let prefs):
      try container.encode(prefs, forKey: .watchPreferences)
    case .speechRelayRequest(let requestID, let audio, let locale):
      try container.encode(requestID, forKey: .requestID)
      try container.encode(audio, forKey: .audio)
      try container.encode(locale, forKey: .locale)
    case .speechRelayReply(let requestID, let text, let errorMessage):
      try container.encode(requestID, forKey: .requestID)
      try container.encodeIfPresent(text, forKey: .text)
      try container.encodeIfPresent(errorMessage, forKey: .errorMessage)
    case .presets(let list):
      try container.encode(list, forKey: .presets)
    case .tavilyKey(let key):
      try container.encodeIfPresent(key, forKey: .tavilyKey)
    }
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    _ = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
    let kind = try container.decode(String.self, forKey: .kind)

    switch kind {
    case "gateways":
      self = .gateways(try container.decode([GatewayConfig].self, forKey: .gateways))
    case "token":
      self = .token(
        gatewayID: try container.decode(UUID.self, forKey: .gatewayID),
        token: try container.decode(String.self, forKey: .token)
      )
    case "revokeToken":
      self = .revokeToken(gatewayID: try container.decodeIfPresent(UUID.self, forKey: .gatewayID))
    case "activeGateway":
      self = .activeGateway(try container.decode(UUID.self, forKey: .gatewayID))
    case "snapshot":
      self = .snapshot(try container.decode(ConversationSnapshot.self, forKey: .snapshot))
    case "index":
      self = .index(try container.decode([ConversationSummary].self, forKey: .index))
    case "message":
      self = .message(
        conversationID: try container.decode(UUID.self, forKey: .conversationID),
        message: try container.decode(ChatMessage.self, forKey: .message)
      )
    case "requestRefresh":
      self = .requestRefresh
    case "adoptedActiveGateway":
      self = .adoptedActiveGateway(try container.decode(UUID.self, forKey: .gatewayID))
    case "adoptedModel":
      self = .adoptedModel(
        gatewayID: try container.decode(UUID.self, forKey: .gatewayID),
        model: try container.decode(String.self, forKey: .model)
      )
    case "requestConversation":
      self = .requestConversation(try container.decode(UUID.self, forKey: .conversationID))
    case "deletedConversation":
      self = .deletedConversation(try container.decode(UUID.self, forKey: .conversationID))
    case "deletedAllConversations":
      self = .deletedAllConversations
    case "watchPreferences":
      self = .watchPreferences(try container.decode(WatchPreferences.self, forKey: .watchPreferences))
    case "speechRelayRequest":
      self = .speechRelayRequest(
        requestID: try container.decode(UUID.self, forKey: .requestID),
        audio: try container.decode(Data.self, forKey: .audio),
        locale: try container.decodeIfPresent(String.self, forKey: .locale) ?? "ru-RU"
      )
    case "speechRelayReply":
      self = .speechRelayReply(
        requestID: try container.decode(UUID.self, forKey: .requestID),
        text: try container.decodeIfPresent(String.self, forKey: .text),
        errorMessage: try container.decodeIfPresent(String.self, forKey: .errorMessage)
      )
    case "presets":
      self = .presets(try container.decode([AssistantPreset].self, forKey: .presets))
    case "tavilyKey":
      self = .tavilyKey(try container.decodeIfPresent(String.self, forKey: .tavilyKey))
    default:
      throw DecodingError.dataCorruptedError(
        forKey: .kind,
        in: container,
        debugDescription: "Unknown SyncEnvelope kind: \(kind)"
      )
    }
  }
}

/// Shared App Group container on a single device (e.g. app + widget extension).
/// Note: App Groups never span across iPhone ↔ Apple Watch; cross-device sync uses WatchConnectivity.
public enum SharedContainer {
  public static let appGroupIdentifier = "group.com.vektor.shared"
  private static let inboxFolder = "SyncInbox"

  public static let defaults: UserDefaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard

  public static var rootURL: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
  }

  public static var inboxURL: URL? {
    guard let rootURL else { return nil }
    let url = rootURL.appendingPathComponent(inboxFolder, isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    } catch {
      return nil
    }
  }

  public static func decodeEnvelope(from data: Data) -> SyncEnvelope? {
    do {
      return try JSONDecoder().decode(SyncEnvelope.self, from: data)
    } catch {
      VLog.error("SyncEnvelope decode failed: \(error.localizedDescription)")
      return nil
    }
  }

  public static func readEnvelope(at url: URL) -> SyncEnvelope? {
    do {
      let data = try Data(contentsOf: url)
      return decodeEnvelope(from: data)
    } catch {
      VLog.error("SyncEnvelope file read failed: \(error.localizedDescription)")
      return nil
    }
  }

  public static var activeGatewayIdentifier: UUID? {
    get {
      guard let raw = defaults.string(forKey: "vektor.activeGateway") else { return nil }
      return UUID(uuidString: raw)
    }
    set {
      defaults.set(newValue?.uuidString, forKey: "vektor.activeGateway")
    }
  }
}
