import Foundation

/// Uploads one recorded file to an OpenAI-compatible `/audio/transcriptions` endpoint.
///
/// Works with OpenAI Whisper, Mistral, Groq, and any self-hosted gateway that implements
/// the same multipart contract.
public struct TranscriptionClient {
  public enum TranscriptionError: Error, LocalizedError {
    case missingToken
    case missingEndpoint
    case httpStatus(code: Int, message: String?)
    case emptyResult

    public var errorDescription: String? {
      switch self {
      case .missingToken: return "No API token is saved for this gateway."
      case .missingEndpoint: return "This gateway has no transcription endpoint."
      case .httpStatus(let code, let message):
        if let message, !message.isEmpty {
          return "Transcription failed (\(code)): \(message)"
        }
        return "Transcription failed (\(code))."
      case .emptyResult: return "No speech was recognized."
      }
    }
  }

  private let session: URLSession
  private let pinningDelegate: PinnedSessionDelegate?

  public init(pinning: PinningConfiguration? = nil, timeout: TimeInterval = 120) {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = timeout
    configuration.timeoutIntervalForResource = timeout
    configuration.waitsForConnectivity = false
    configuration.httpShouldSetCookies = false

    if let pinning, pinning.isEnabled {
      let delegate = PinnedSessionDelegate(configuration: pinning)
      self.pinningDelegate = delegate
      self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    } else {
      self.pinningDelegate = nil
      self.session = URLSession(configuration: configuration)
    }
  }

  public func transcribe(audioURL: URL, gateway: GatewayConfig, token: String) async throws -> String {
    let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw TranscriptionError.missingToken }
    guard let endpoint = gateway.transcriptionURL else { throw TranscriptionError.missingEndpoint }

    let audioData: Data
    do {
      audioData = try Data(contentsOf: audioURL)
    } catch {
      throw TranscriptionError.emptyResult
    }

    let boundary = "vektor-\(UUID().uuidString)"
    var body = Data()
    func append(_ text: String) {
      body.append(Data(text.utf8))
    }

    append("--\(boundary)\r\n")
    append("Content-Disposition: form-data; name=\"model\"\r\n\r\n")
    append(gateway.speechModel)
    append("\r\n")

    append("--\(boundary)\r\n")
    append("Content-Disposition: form-data; name=\"response_format\"\r\n\r\n")
    append("json")
    append("\r\n")

    append("--\(boundary)\r\n")
    append("Content-Disposition: form-data; name=\"file\"; filename=\"voice.m4a\"\r\n")
    append("Content-Type: audio/m4a\r\n\r\n")
    body.append(audioData)
    append("\r\n--\(boundary)--\r\n")

    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    request.setValue("Vektor/1.0", forHTTPHeaderField: "User-Agent")
    request.httpBody = body

    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw TranscriptionError.httpStatus(code: -1, message: nil)
    }
    guard (200..<300).contains(http.statusCode) else {
      let message = String(data: data, encoding: .utf8)
      throw TranscriptionError.httpStatus(code: http.statusCode, message: message.map { String($0.prefix(300)) })
    }

    let text: String?
    if let envelope = try? JSONDecoder().decode(TranscriptionEnvelope.self, from: data) {
      text = envelope.text
    } else {
      text = String(data: data, encoding: .utf8)
    }

    let result = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !result.isEmpty else { throw TranscriptionError.emptyResult }
    return result
  }
}
