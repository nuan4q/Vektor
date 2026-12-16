import Foundation

/// OpenAI-compatible `/v1/chat/completions` client.
///
/// Two hard rules are encoded here rather than in the view models:
///
/// - **Always stream.** An active chat request is a foreground streaming request even
///   when the message carries images. A background `URLSessionConfiguration` with
///   `stream: false` and a multi-megabyte base64 body is what makes a proxy stall and
///   `nsurlsessiond` hang; this client has no background configuration at all.
/// - **Fail fast and visibly.** Connection and first-byte waits are bounded, so a dead
///   gateway produces a retryable failure instead of a spinner that never ends.
public final class ChatCompletionClient {
  public struct Timeouts: Sendable {
    /// How long the gateway may stay silent before the first byte (or between chunks).
    ///
    /// Reasoning models and photo-heavy prompts can think for minutes before they emit
    /// the first token, and many proxies send no headers until then. A 30-second idle
    /// timer used to abort those answers while the model was still working.
    public var firstByte: TimeInterval
    /// Total time an individual request may stay open while streaming.
    public var resource: TimeInterval

    public init(firstByte: TimeInterval = 900, resource: TimeInterval = 3600) {
      self.firstByte = firstByte
      self.resource = resource
    }

    public static let `default` = Timeouts()
  }

  private let session: URLSession
  private let pinningDelegate: PinnedSessionDelegate?
  private let encoder: JSONEncoder

  public init(pinning: PinningConfiguration? = nil, timeouts: Timeouts = .default) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = timeouts.firstByte
    configuration.timeoutIntervalForResource = timeouts.resource
    configuration.waitsForConnectivity = false
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpAdditionalHeaders = ["Accept-Encoding": "identity"]

    if let pinning, pinning.isEnabled {
      let delegate = PinnedSessionDelegate(configuration: pinning)
      self.pinningDelegate = delegate
      self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    } else {
      self.pinningDelegate = nil
      self.session = URLSession(configuration: configuration)
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = []
    self.encoder = encoder
  }

  // MARK: - Request

  public func makeRequest(
    gateway: GatewayConfig,
    token: String,
    messages: [ChatMessage],
    stream: Bool = true,
    enableWebSearchTool: Bool = false,
    extraWireMessages: [ChatCompletionRequest.Message] = []
  ) throws -> URLRequest {
    let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedToken.isEmpty else { throw ChatStreamError.missingToken }
    guard gateway.baseURL.scheme == "https" || gateway.baseURL.scheme == "http" else {
      throw ChatStreamError.invalidGatewayURL
    }

    var request = URLRequest(url: gateway.chatCompletionsURL)
    request.httpMethod = "POST"
    request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(stream ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
    request.setValue("Vektor/1.0 (iOS; watchOS)", forHTTPHeaderField: "User-Agent")

    var wireMessages = ChatCompletionRequest.messages(systemPrompt: gateway.systemPrompt, history: messages)
    wireMessages.append(contentsOf: extraWireMessages)

    let payload = ChatCompletionRequest(
      model: gateway.model,
      messages: wireMessages,
      temperature: gateway.temperature,
      maxTokens: gateway.maxTokens,
      stream: stream,
      tools: enableWebSearchTool ? [.webSearch] : nil
    )
    request.httpBody = try encoder.encode(payload)
    return request
  }

  // MARK: - Streaming

  /// Streams one assistant answer. Throws synchronously for configuration problems so the
  /// UI can show them without creating a task.
  public func stream(
    gateway: GatewayConfig,
    token: String,
    messages: [ChatMessage],
    enableWebSearchTool: Bool = false,
    extraWireMessages: [ChatCompletionRequest.Message] = []
  ) throws -> AsyncThrowingStream<StreamChunk, Error> {
    let request = try makeRequest(
      gateway: gateway,
      token: token,
      messages: messages,
      stream: true,
      enableWebSearchTool: enableWebSearchTool,
      extraWireMessages: extraWireMessages
    )
    return SSEStreamParser.stream(request: request, session: session)
  }

  /// Non-streaming request, used only by tests and by the transcription health check.
  /// The chat surface never uses it: see the class documentation.
  public func sendOnce(
    gateway: GatewayConfig,
    token: String,
    messages: [ChatMessage]
  ) async throws -> String {
    let request = try makeRequest(gateway: gateway, token: token, messages: messages, stream: false)
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw ChatStreamError.invalidResponse }
    guard (200..<300).contains(http.statusCode) else {
      let body = String(data: data, encoding: .utf8)
      throw ChatStreamError.httpStatus(code: http.statusCode, message: body)
    }
    guard let chunk = try SSEStreamParser.parseWholeJSON(data), !chunk.delta.isEmpty else {
      throw ChatStreamError.emptyAnswer
    }
    return chunk.delta
  }

  public func invalidate() {
    session.invalidateAndCancel()
  }

  // MARK: - Model discovery

  /// Fetches the model IDs advertised by `GET /models`.
  ///
  /// The request reuses the same session as chat, so certificate pinning and the
  /// Bearer token behave identically. Returned IDs are de-duplicated and keep the
  /// gateway's order, which is usually "best first".
  public func listModels(gateway: GatewayConfig, token: String) async throws -> [String] {
    let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedToken.isEmpty else { throw ChatStreamError.missingToken }

    var request = URLRequest(url: gateway.modelsURL)
    request.httpMethod = "GET"
    request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Vektor/1.0 (iOS; watchOS)", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw ChatStreamError.invalidResponse }
    guard (200..<300).contains(http.statusCode) else {
      throw ChatStreamError.httpStatus(code: http.statusCode, message: Self.errorMessage(from: data))
    }
    return Self.modelIDs(from: data)
  }

  private static func modelIDs(from data: Data) -> [String] {
    let decoder = JSONDecoder()
    let ids: [String]
    if let envelope = try? decoder.decode(ModelListEnvelope.self, from: data) {
      ids = envelope.data.compactMap(\.id)
    } else if let plain = try? decoder.decode([String].self, from: data) {
      ids = plain
    } else {
      ids = []
    }

    var seen = Set<String>()
    return ids
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  private static func errorMessage(from data: Data) -> String? {
    guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
        return message
      }
      if let message = object["message"] as? String {
        return message
      }
    }
    return String(trimmed.prefix(300))
  }
}

private struct ModelListEnvelope: Decodable {
  struct Model: Decodable {
    let id: String?
  }

  let data: [Model]
}
