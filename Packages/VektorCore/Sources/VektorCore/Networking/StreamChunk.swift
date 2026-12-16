import Foundation

/// Incremental tool-call delta streamed by OpenAI-compatible gateways.
public struct StreamToolCallDelta: Sendable, Equatable {
  public var index: Int
  public var id: String?
  public var name: String?
  public var argumentsDelta: String?

  public init(index: Int, id: String? = nil, name: String? = nil, argumentsDelta: String? = nil) {
    self.index = index
    self.id = id
    self.name = name
    self.argumentsDelta = argumentsDelta
  }
}

/// Completed tool call accumulated from stream deltas.
public struct CompletedToolCall: Sendable, Equatable {
  public var id: String
  public var name: String
  public var arguments: String

  public init(id: String, name: String, arguments: String) {
    self.id = id
    self.name = name
    self.arguments = arguments
  }

  /// Extracts `"query"` from JSON arguments like `{"query":"weather in Moscow"}`.
  public var parsedQuery: String? {
    guard let data = arguments.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let q = obj["query"] as? String else {
      return nil
    }
    let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

/// Accumulates streamed `StreamToolCallDelta` chunks by index into complete tool calls.
public struct ToolCallAccumulator: Sendable {
  private struct Partial {
    var id: String = ""
    var name: String = ""
    var arguments: String = ""
  }

  private var byIndex: [Int: Partial] = [:]

  public init() {}

  public var isEmpty: Bool { byIndex.isEmpty }

  public mutating func append(_ deltas: [StreamToolCallDelta]) {
    for d in deltas {
      var entry = byIndex[d.index] ?? Partial()
      if let id = d.id, !id.isEmpty { entry.id = id }
      if let name = d.name, !name.isEmpty { entry.name += name }
      if let args = d.argumentsDelta, !args.isEmpty { entry.arguments += args }
      byIndex[d.index] = entry
    }
  }

  public func completed() -> [CompletedToolCall] {
    byIndex.keys.sorted().compactMap { idx in
      guard let entry = byIndex[idx], !entry.name.isEmpty else { return nil }
      let id = entry.id.isEmpty ? "call_\(idx)" : entry.id
      return CompletedToolCall(id: id, name: entry.name, arguments: entry.arguments)
    }
  }
}

/// One incremental piece of an assistant answer.
public struct StreamChunk: Sendable, Equatable {
  /// New text since the previous chunk. Empty for metadata-only chunks.
  public var delta: String
  /// New reasoning / chain-of-thought text (from `reasoning_content` or `reasoning`).
  public var reasoningDelta: String
  public var usage: TokenUsage?
  public var toolCallDeltas: [StreamToolCallDelta]
  /// True for the terminating `[DONE]` marker.
  public var isFinal: Bool

  public init(
    delta: String = "",
    reasoningDelta: String = "",
    usage: TokenUsage? = nil,
    toolCallDeltas: [StreamToolCallDelta] = [],
    isFinal: Bool = false
  ) {
    self.delta = delta
    self.reasoningDelta = reasoningDelta
    self.usage = usage
    self.toolCallDeltas = toolCallDeltas
    self.isFinal = isFinal
  }
}

/// Incrementally splits `<think>...</think>` blocks out of streamed content deltas
/// for gateways/models that emit reasoning inline instead of via `reasoning_content`.
public struct ThinkTagSplitter: Sendable {
  private static let openTag = "<think>"
  private static let closeTag = "</think>"

  private var inThink = false
  private var pending = ""

  public init() {}

  public mutating func push(_ chunk: String) -> (reasoning: String, content: String) {
    guard !chunk.isEmpty else { return ("", "") }
    pending += chunk
    var reasoningOut = ""
    var contentOut = ""

    while !pending.isEmpty {
      let target = inThink ? Self.closeTag : Self.openTag
      if let range = pending.range(of: target, options: .caseInsensitive) {
        let before = String(pending[..<range.lowerBound])
        if inThink {
          reasoningOut += before
        } else {
          contentOut += before
        }
        pending = String(pending[range.upperBound...])
        inThink.toggle()
      } else {
        // Keep a short tail in case the tag is split across chunks.
        let keepCount = Self.partialSuffixLength(in: pending, matchingPrefixOf: target)
        let emitCount = pending.count - keepCount
        if emitCount > 0 {
          let splitIdx = pending.index(pending.startIndex, offsetBy: emitCount)
          let safe = String(pending[..<splitIdx])
          if inThink {
            reasoningOut += safe
          } else {
            contentOut += safe
          }
          pending = String(pending[splitIdx...])
        }
        break
      }
    }

    return (reasoningOut, contentOut)
  }

  public mutating func flush() -> (reasoning: String, content: String) {
    guard !pending.isEmpty else { return ("", "") }
    let tail = pending
    pending = ""
    return inThink ? (tail, "") : ("", tail)
  }

  private static func partialSuffixLength(in text: String, matchingPrefixOf tag: String) -> Int {
    let lowerText = text.lowercased()
    let lowerTag = tag.lowercased()
    let maxLen = min(lowerText.count, lowerTag.count - 1)
    guard maxLen > 0 else { return 0 }
    for len in stride(from: maxLen, through: 1, by: -1) {
      if lowerText.hasSuffix(String(lowerTag.prefix(len))) {
        return len
      }
    }
    return 0
  }
}

/// An error the chat surface can show and retry.
public enum ChatStreamError: Error, LocalizedError, Equatable {
  case missingToken
  case invalidGatewayURL
  case httpStatus(code: Int, message: String?)
  case gatewayError(String)
  case invalidResponse
  case emptyAnswer

  public var errorDescription: String? {
    switch self {
    case .missingToken:
      return "Не сохранён API-токен для этого шлюза."
    case .invalidGatewayURL:
      return "Некорректный адрес шлюза."
    case .httpStatus(let code, let message):
      if let message, !message.isEmpty {
        return "Шлюз ответил \(code): \(message)"
      }
      return "Шлюз ответил ошибкой \(code)."
    case .gatewayError(let message):
      return "Ошибка шлюза: \(message)"
    case .invalidResponse:
      return "Шлюз вернул ответ в непонятном формате."
    case .emptyAnswer:
      return "Шлюз вернул пустой ответ."
    }
  }

  /// Short recovery hint shown under the failure in the transcript.
  public var recoverySuggestion: String? {
    switch self {
    case .missingToken:
      return "Добавьте токен в настройках."
    case .invalidGatewayURL:
      return "Проверьте URL шлюза в настройках."
    case .httpStatus(let code, _):
      if code == 401 || code == 403 { return "Проверьте токен в настройках." }
      if code == 429 { return "Подождите немного и повторите." }
      return "Повторите запрос или смените шлюз."
    case .gatewayError:
      return "Повторите запрос или проверьте настройки модели."
    case .invalidResponse, .emptyAnswer:
      return "Повторите отправку сообщения."
    }
  }
}

// MARK: - Wire types

public struct ChatCompletionRequest: Encodable {
  public struct Message: Encodable {
    public enum Content: Encodable {
      case text(String)
      case parts([Part])

      public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let text):
          try container.encode(text)
        case .parts(let parts):
          try container.encode(parts)
        }
      }
    }

    public struct Part: Encodable {
      public enum CodingKeys: String, CodingKey {
        case type
        case text
        case imageURL = "image_url"
      }

      public struct ImageURLPayload: Encodable {
        public var url: String
        public init(url: String) { self.url = url }
      }

      public var type: String
      public var text: String?
      public var imageURL: ImageURLPayload?

      public init(text: String) {
        self.type = "text"
        self.text = text
        self.imageURL = nil
      }

      public init(imageURL: String) {
        self.type = "image_url"
        self.text = nil
        self.imageURL = ImageURLPayload(url: imageURL)
      }
    }

    public struct ToolCallPayload: Encodable {
      public struct FunctionPayload: Encodable {
        public var name: String
        public var arguments: String
        public init(name: String, arguments: String) {
          self.name = name
          self.arguments = arguments
        }
      }
      public var id: String
      public var type: String = "function"
      public var function: FunctionPayload
      public init(id: String, name: String, arguments: String) {
        self.id = id
        self.function = FunctionPayload(name: name, arguments: arguments)
      }
    }

    public enum CodingKeys: String, CodingKey {
      case role
      case content
      case toolCalls = "tool_calls"
      case toolCallID = "tool_call_id"
    }

    public var role: String
    public var content: Content?
    public var toolCalls: [ToolCallPayload]?
    public var toolCallID: String?

    public init(
      role: String,
      content: Content?,
      toolCalls: [ToolCallPayload]? = nil,
      toolCallID: String? = nil
    ) {
      self.role = role
      self.content = content
      self.toolCalls = toolCalls
      self.toolCallID = toolCallID
    }
  }

  public struct ToolDefinition: Encodable {
    public struct FunctionSpec: Encodable {
      public struct Parameters: Encodable {
        public struct Property: Encodable {
          public var type: String
          public var description: String
        }
        public var type: String = "object"
        public var properties: [String: Property]
        public var required: [String]
      }
      public var name: String
      public var description: String
      public var parameters: Parameters
    }
    public var type: String = "function"
    public var function: FunctionSpec

    public static let webSearch = ToolDefinition(
      function: FunctionSpec(
        name: "web_search",
        description: "Search the internet via Tavily ONLY when the user asks about current events, live prices, weather, news, recent releases, or up-to-date facts you are unsure about. Do NOT call for math, coding, translations, or general knowledge.",
        parameters: FunctionSpec.Parameters(
          properties: [
            "query": FunctionSpec.Parameters.Property(
              type: "string",
              description: "Concise search query in the most relevant language."
            )
          ],
          required: ["query"]
        )
      )
    )
  }

  public enum CodingKeys: String, CodingKey {
    case model
    case messages
    case temperature
    case maxTokens = "max_tokens"
    case stream
    case streamOptions = "stream_options"
    case tools
    case toolChoice = "tool_choice"
  }

  public var model: String
  public var messages: [Message]
  public var temperature: Double
  public var maxTokens: Int
  public var stream: Bool
  public var streamOptions: [String: Bool]?
  public var tools: [ToolDefinition]?
  public var toolChoice: String?

  public init(
    model: String,
    messages: [Message],
    temperature: Double,
    maxTokens: Int,
    stream: Bool,
    tools: [ToolDefinition]? = nil
  ) {
    self.model = model
    self.messages = messages
    self.temperature = temperature
    self.maxTokens = maxTokens
    self.stream = stream
    self.streamOptions = stream ? ["include_usage": true] : nil
    if let tools, !tools.isEmpty {
      self.tools = tools
      self.toolChoice = "auto"
    } else {
      self.tools = nil
      self.toolChoice = nil
    }
  }

  /// Builds the wire messages for a conversation, converting pre-compressed images into
  /// `data:` URLs so a single streaming request carries text and pictures together.
  public static func messages(systemPrompt: String, history: [ChatMessage]) -> [Message] {
    var result: [Message] = []
    let prompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    if !prompt.isEmpty {
      result.append(Message(role: "system", content: .text(prompt)))
    }
    for message in history where message.role != .system {
      let role = message.role.rawValue
      if message.attachments.isEmpty {
        result.append(Message(role: role, content: .text(message.wireText())))
      } else {
        var parts: [Message.Part] = [Message.Part(text: message.text)]
        for attachment in message.attachments {
          parts.append(Message.Part(imageURL: attachment.dataURL))
        }
        result.append(Message(role: role, content: .parts(parts)))
      }
    }
    return result
  }
}

// MARK: - Streaming envelopes

struct ChatCompletionChunkEnvelope: Decodable {
  struct ToolCallItem: Decodable {
    struct FunctionItem: Decodable {
      let name: String?
      let arguments: String?
    }
    let index: Int?
    let id: String?
    let function: FunctionItem?
  }

  struct Choice: Decodable {
    struct Delta: Decodable {
      let content: String?
      let reasoningContent: String?
      let reasoning: String?
      let toolCalls: [ToolCallItem]?

      enum CodingKeys: String, CodingKey {
        case content
        case reasoningContent = "reasoning_content"
        case reasoning
        case toolCalls = "tool_calls"
      }
    }
    struct MessageContent: Decodable {
      let content: String?
      let reasoningContent: String?
      let reasoning: String?
      let toolCalls: [ToolCallItem]?

      enum CodingKeys: String, CodingKey {
        case content
        case reasoningContent = "reasoning_content"
        case reasoning
        case toolCalls = "tool_calls"
      }
    }
    let delta: Delta?
    let message: MessageContent?
    let text: String?
    let finishReason: String?

    enum CodingKeys: String, CodingKey {
      case delta
      case message
      case text
      case finishReason = "finish_reason"
    }
  }

  struct Usage: Decodable {
    let promptTokens: Int?
    let completionTokens: Int?
    let totalTokens: Int?

    enum CodingKeys: String, CodingKey {
      case promptTokens = "prompt_tokens"
      case completionTokens = "completion_tokens"
      case totalTokens = "total_tokens"
    }

    var tokenUsage: TokenUsage {
      TokenUsage(
        promptTokens: promptTokens ?? 0,
        completionTokens: completionTokens ?? 0,
        totalTokens: totalTokens ?? ((promptTokens ?? 0) + (completionTokens ?? 0))
      )
    }
  }

  let choices: [Choice]?
  let usage: Usage?

  var text: String? {
    guard let choice = choices?.first else { return nil }
    if let delta = choice.delta?.content, !delta.isEmpty { return delta }
    if let message = choice.message?.content, !message.isEmpty { return message }
    if let text = choice.text, !text.isEmpty { return text }
    return nil
  }

  var reasoningText: String? {
    guard let choice = choices?.first else { return nil }
    if let r = choice.delta?.reasoningContent, !r.isEmpty { return r }
    if let r = choice.delta?.reasoning, !r.isEmpty { return r }
    if let r = choice.message?.reasoningContent, !r.isEmpty { return r }
    if let r = choice.message?.reasoning, !r.isEmpty { return r }
    return nil
  }

  var tokenUsage: TokenUsage? {
    guard let usage else { return nil }
    return usage.tokenUsage
  }

  var toolCallDeltas: [StreamToolCallDelta] {
    guard let choice = choices?.first else { return [] }
    let items = choice.delta?.toolCalls ?? choice.message?.toolCalls ?? []
    return items.enumerated().map { offset, item in
      StreamToolCallDelta(
        index: item.index ?? offset,
        id: item.id,
        name: item.function?.name,
        argumentsDelta: item.function?.arguments
      )
    }
  }
}

struct TranscriptionEnvelope: Decodable {
  let text: String?
}
