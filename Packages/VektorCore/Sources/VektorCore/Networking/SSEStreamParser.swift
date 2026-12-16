import Foundation

/// Reads an OpenAI-compatible `stream: true` response line by line.
///
/// The sequence is deliberate:
///
/// 1. `URLSession.bytes(for:)` opens the response; the HTTP status is checked before a
///    single line is parsed, so a 401 body becomes a readable error instead of a decode
///    failure.
/// 2. A gateway that ignores `stream` and answers `application/json` is detected from
///    `Content-Type` and decoded once, so the app never hangs waiting for `data:` lines
///    that will not arrive.
/// 3. Otherwise `data:` lines are accumulated per SSE event (preserving multi-line events
///    until a blank line) and decoded incrementally; `[DONE]` terminates.
public enum SSEStreamParser {
  public static func stream(request: URLRequest, session: URLSession) -> AsyncThrowingStream<StreamChunk, Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          let (bytes, response) = try await session.bytes(for: request)
          guard let http = response as? HTTPURLResponse else {
            throw ChatStreamError.invalidResponse
          }

          let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()

          guard (200..<300).contains(http.statusCode) else {
            let body = try await collectText(bytes: bytes, limit: 4096)
            throw ChatStreamError.httpStatus(code: http.statusCode, message: summarize(body))
          }

          if contentType.contains("application/json"), !contentType.contains("event-stream") {
            let data = try await collectData(bytes: bytes, limit: 1_048_576)
            if let chunk = try parseWholeJSON(data) {
              continuation.yield(chunk)
            }
            continuation.finish()
            return
          }

          // Read raw bytes into lines ourselves because Foundation's `bytes.lines` skips
          // empty lines, which breaks SSE event boundaries for multi-line `data:` events.
          var lineBuffer = Data()
          lineBuffer.reserveCapacity(1024)
          var eventDataLines: [String] = []

          func flushEvent() throws -> Bool {
            guard !eventDataLines.isEmpty else { return false }
            let payload = eventDataLines.joined(separator: "\n")
            eventDataLines.removeAll(keepingCapacity: true)
            if let chunk = try parsePayload(payload) {
              if case .terminated = continuation.yield(chunk) {
                return true
              }
              if chunk.isFinal {
                return true
              }
            }
            return false
          }

          for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 0x0A { // '\n'
              if lineBuffer.last == 0x0D { // strip '\r'
                lineBuffer.removeLast()
              }
              let line = String(data: lineBuffer, encoding: .utf8) ?? ""
              lineBuffer.removeAll(keepingCapacity: true)

              let trimmed = line.trimmingCharacters(in: .whitespaces)
              if trimmed.isEmpty {
                if try flushEvent() {
                  continuation.finish()
                  return
                }
                continue
              }

              if let dataPart = extractDataField(from: line) {
                eventDataLines.append(dataPart)
              }
            } else {
              lineBuffer.append(byte)
            }
          }

          // Handle final unterminated line and trailing event at EOF.
          if !lineBuffer.isEmpty {
            if lineBuffer.last == 0x0D { lineBuffer.removeLast() }
            if let line = String(data: lineBuffer, encoding: .utf8),
               let dataPart = extractDataField(from: line) {
              eventDataLines.append(dataPart)
            }
          }
          _ = try flushEvent()
          continuation.finish()
        } catch is CancellationError {
          continuation.finish()
        } catch let urlError as URLError where urlError.code == .cancelled {
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }

      continuation.onTermination = { _ in
        task.cancel()
      }
    }
  }

  // MARK: - Line & Event parsing

  /// Extracts the payload after `data:` (stripping a single leading space per SSE spec, and BOM).
  public static func extractDataField(from rawLine: String) -> String? {
    var line = rawLine
    if line.hasPrefix("\u{FEFF}") {
      line.removeFirst()
    }
    let trimmedLeading = line.trimmingCharacters(in: .whitespaces)
    guard trimmedLeading.hasPrefix("data:") else { return nil }
    var value = String(trimmedLeading.dropFirst(5))
    if value.hasPrefix(" ") {
      value.removeFirst()
    }
    return value
  }

  /// Parses an accumulated SSE `data:` payload (which may span multiple lines).
  public static func parsePayload(_ rawPayload: String) throws -> StreamChunk? {
    var payload = rawPayload
    if payload.hasPrefix("\u{FEFF}") {
      payload.removeFirst()
    }
    payload = payload.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !payload.isEmpty else { return nil }

    if payload == "[DONE]" {
      return StreamChunk(isFinal: true)
    }

    guard let data = payload.data(using: .utf8) else { return nil }

    if let errorMessage = extractGatewayError(from: data) {
      throw ChatStreamError.gatewayError(errorMessage)
    }

    guard let envelope = try? JSONDecoder().decode(ChatCompletionChunkEnvelope.self, from: data) else {
      return nil
    }

    let text = envelope.text ?? ""
    let reasoning = envelope.reasoningText ?? ""
    let usage = envelope.tokenUsage
    let toolCalls = envelope.toolCallDeltas
    if text.isEmpty, reasoning.isEmpty, usage == nil, toolCalls.isEmpty {
      return nil
    }
    return StreamChunk(
      delta: text,
      reasoningDelta: reasoning,
      usage: usage,
      toolCallDeltas: toolCalls,
      isFinal: false
    )
  }

  /// Parses a single `data:` line directly (convenience helper for tests).
  public static func parse(line rawLine: String) throws -> StreamChunk? {
    guard let payload = extractDataField(from: rawLine) else { return nil }
    return try parsePayload(payload)
  }

  /// Parses a multi-line SSE text buffer into chunks (for deterministic unit testing).
  public static func parseEvents(from rawText: String) throws -> [StreamChunk] {
    var chunks: [StreamChunk] = []
    var eventDataLines: [String] = []

    let normalized = rawText.replacingOccurrences(of: "\r\n", with: "\n")
    for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(rawLine)
      if line.trimmingCharacters(in: .whitespaces).isEmpty {
        if !eventDataLines.isEmpty {
          let payload = eventDataLines.joined(separator: "\n")
          eventDataLines.removeAll(keepingCapacity: true)
          if let chunk = try parsePayload(payload) {
            chunks.append(chunk)
            if chunk.isFinal { return chunks }
          }
        }
        continue
      }
      if let dataPart = extractDataField(from: line) {
        eventDataLines.append(dataPart)
      }
    }

    if !eventDataLines.isEmpty {
      let payload = eventDataLines.joined(separator: "\n")
      if let chunk = try parsePayload(payload) {
        chunks.append(chunk)
      }
    }
    return chunks
  }

  public static func parseWholeJSON(_ data: Data) throws -> StreamChunk? {
    if let errorMessage = extractGatewayError(from: data) {
      throw ChatStreamError.gatewayError(errorMessage)
    }
    guard let envelope = try? JSONDecoder().decode(ChatCompletionChunkEnvelope.self, from: data) else {
      return nil
    }
    let text = envelope.text ?? ""
    let reasoning = envelope.reasoningText ?? ""
    let usage = envelope.tokenUsage
    let toolCalls = envelope.toolCallDeltas
    if text.isEmpty, reasoning.isEmpty, usage == nil, toolCalls.isEmpty { return nil }
    return StreamChunk(
      delta: text,
      reasoningDelta: reasoning,
      usage: usage,
      toolCallDeltas: toolCalls,
      isFinal: true
    )
  }

  // MARK: - Body helpers

  private static func extractGatewayError(from data: Data) -> String? {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    if let error = object["error"] as? [String: Any] {
      if let message = error["message"] as? String, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return message
      }
      if let code = error["code"] as? String, !code.isEmpty {
        return code
      }
      return "Неизвестная ошибка шлюза"
    }
    if let errorString = object["error"] as? String, !errorString.isEmpty {
      return errorString
    }
    return nil
  }

  private static func collectText(bytes: URLSession.AsyncBytes, limit: Int) async throws -> String {
    let data = try await collectData(bytes: bytes, limit: limit)
    return String(data: data, encoding: .utf8) ?? ""
  }

  private static func collectData(bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
    var data = Data()
    data.reserveCapacity(4096)
    for try await byte in bytes {
      data.append(byte)
      if data.count >= limit { break }
    }
    return data
  }

  /// Pulls the human-readable part out of a gateway error body without dumping JSON at
  /// the user.
  private static func summarize(_ body: String) -> String? {
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let data = trimmed.data(using: .utf8),
       let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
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
