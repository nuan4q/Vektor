import Foundation

/// A known OpenAI-compatible endpoint. The preset only fills defaults; every field
/// stays editable because self-hosted gateways and proxies differ.
public enum GatewayPreset: String, Codable, Sendable, CaseIterable, Identifiable {
  case openAICompatible
  case openAI
  case mistral
  case groq
  case custom

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .openAICompatible: return "OpenAI-compatible"
    case .openAI: return "OpenAI"
    case .mistral: return "Mistral"
    case .groq: return "Groq"
    case .custom: return "Custom"
    }
  }

  public var defaultBaseURL: String {
    switch self {
    case .openAICompatible: return "https://api.openai.com/v1"
    case .openAI: return "https://api.openai.com/v1"
    case .mistral: return "https://api.mistral.ai/v1"
    case .groq: return "https://api.groq.com/openai/v1"
    case .custom: return ""
    }
  }

  public var defaultChatModel: String {
    switch self {
    case .openAICompatible: return "gpt-4o-mini"
    case .openAI: return "gpt-4o-mini"
    case .mistral: return "mistral-large-latest"
    case .groq: return "llama-3.3-70b-versatile"
    case .custom: return ""
    }
  }

  /// Speech-to-text is a separate provider choice because a chat gateway often has
  /// no audio endpoint.
  public var defaultSpeechModel: String {
    switch self {
    case .mistral: return "whisper-large-v3"
    default: return "whisper-1"
    }
  }

  public var defaultSpeechURL: String {
    switch self {
    case .mistral: return "https://api.mistral.ai/v1"
    case .groq: return "https://api.groq.com/openai/v1"
    default: return "https://api.openai.com/v1"
    }
  }
}

/// Where audio transcription is sent.
public enum SpeechProvider: String, Codable, Sendable, CaseIterable, Identifiable {
  case openAIWhisper
  case mistral
  case groq
  case custom
  case device

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .openAIWhisper: return "OpenAI Whisper"
    case .mistral: return "Mistral"
    case .groq: return "Groq"
    case .custom: return "Custom endpoint"
    case .device: return "On device (iPhone)"
    }
  }
}

/// One gateway configuration. The Bearer token is never part of this value — it lives
/// in the Keychain under `keychainAccount` and travels to the watch inside an
/// encrypted WatchConnectivity message.
public struct GatewayConfig: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var name: String
  public var preset: GatewayPreset
  public var baseURL: URL
  public var model: String
  public var keychainAccount: String
  public var systemPrompt: String
  public var temperature: Double
  public var maxTokens: Int
  public var requiresCertificatePinning: Bool
  public var pinnedCertificateHashes: [String]
  public var speechProvider: SpeechProvider
  public var speechModel: String
  public var speechBaseURL: URL?
  public var speaksAnswersAloud: Bool
  public var syncToWatch: Bool

  public init(
    id: UUID = UUID(),
    name: String,
    preset: GatewayPreset = .openAICompatible,
    baseURL: URL,
    model: String,
    keychainAccount: String,
    systemPrompt: String = "You are Vektor, a concise assistant. Answer in Markdown. Use LaTeX between $…$ or $$…$$ for formulas.",
    temperature: Double = 0.7,
    maxTokens: Int = 2048,
    requiresCertificatePinning: Bool = false,
    pinnedCertificateHashes: [String] = [],
    speechProvider: SpeechProvider = .openAIWhisper,
    speechModel: String = "whisper-1",
    speechBaseURL: URL? = nil,
    speaksAnswersAloud: Bool = false,
    syncToWatch: Bool = true
  ) {
    self.id = id
    self.name = name
    self.preset = preset
    self.baseURL = baseURL
    self.model = model
    self.keychainAccount = keychainAccount
    self.systemPrompt = systemPrompt
    self.temperature = temperature
    self.maxTokens = maxTokens
    self.requiresCertificatePinning = requiresCertificatePinning
    self.pinnedCertificateHashes = pinnedCertificateHashes
    self.speechProvider = speechProvider
    self.speechModel = speechModel
    self.speechBaseURL = speechBaseURL
    self.speaksAnswersAloud = speaksAnswersAloud
    self.syncToWatch = syncToWatch
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, preset, baseURL, model, keychainAccount, systemPrompt, temperature, maxTokens
    case requiresCertificatePinning, pinnedCertificateHashes
    case speechProvider, speechModel, speechBaseURL, speaksAnswersAloud, syncToWatch
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    preset = try c.decodeIfPresent(GatewayPreset.self, forKey: .preset) ?? .openAICompatible
    baseURL = try c.decode(URL.self, forKey: .baseURL)
    model = try c.decode(String.self, forKey: .model)
    keychainAccount = try c.decode(String.self, forKey: .keychainAccount)
    systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? ""
    temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.7
    maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 2048
    requiresCertificatePinning = try c.decodeIfPresent(Bool.self, forKey: .requiresCertificatePinning) ?? false
    pinnedCertificateHashes = try c.decodeIfPresent([String].self, forKey: .pinnedCertificateHashes) ?? []
    speechProvider = try c.decodeIfPresent(SpeechProvider.self, forKey: .speechProvider) ?? .openAIWhisper
    speechModel = try c.decodeIfPresent(String.self, forKey: .speechModel) ?? "whisper-1"
    speechBaseURL = try c.decodeIfPresent(URL.self, forKey: .speechBaseURL)
    speaksAnswersAloud = try c.decodeIfPresent(Bool.self, forKey: .speaksAnswersAloud) ?? false
    syncToWatch = try c.decodeIfPresent(Bool.self, forKey: .syncToWatch) ?? true
  }

  public static func makeDefault(name: String = "OpenAI", account: String = "gateway-default") -> GatewayConfig {
    GatewayConfig(
      name: name,
      preset: .openAICompatible,
      baseURL: URL(string: GatewayPreset.openAICompatible.defaultBaseURL)!,
      model: GatewayPreset.openAICompatible.defaultChatModel,
      keychainAccount: account
    )
  }

  // MARK: - Endpoints

  private var normalizedBase: String {
    var text = baseURL.absoluteString
    while text.hasSuffix("/") {
      text.removeLast()
    }
    return text
  }

  public var chatCompletionsURL: URL {
    let base = normalizedBase
    if base.hasSuffix("/chat/completions") {
      return URL(string: base) ?? baseURL
    }
    if base.hasSuffix("/v1") || base.hasSuffix("/openai/v1") {
      return URL(string: base + "/chat/completions") ?? baseURL
    }
    return URL(string: base + "/v1/chat/completions") ?? baseURL
  }

  /// `GET /models` for the same endpoint family as `chatCompletionsURL`.
  ///
  /// OpenAI-compatible gateways (OpenAI, Groq, Mistral, OpenRouter, self-hosted
  /// proxies) expose their model list here, so the editor can discover IDs instead of
  /// asking the user to type them from memory.
  public var modelsURL: URL {
    let base = normalizedBase
    if base.hasSuffix("/models") {
      return URL(string: base) ?? baseURL
    }
    if base.hasSuffix("/chat/completions") {
      let root = String(base.dropLast("/chat/completions".count))
      return URL(string: root + "/models") ?? baseURL
    }
    if base.hasSuffix("/v1") || base.hasSuffix("/openai/v1") {
      return URL(string: base + "/models") ?? baseURL
    }
    return URL(string: base + "/v1/models") ?? baseURL
  }

  public var transcriptionURL: URL? {
    let raw: String
    if let speechBaseURL {
      raw = speechBaseURL.absoluteString
    } else {
      raw = preset.defaultSpeechURL
    }
    var base = raw
    while base.hasSuffix("/") {
      base.removeLast()
    }
    guard !base.isEmpty else { return nil }
    if base.hasSuffix("/audio/transcriptions") {
      return URL(string: base)
    }
    if base.hasSuffix("/v1") || base.hasSuffix("/openai/v1") {
      return URL(string: base + "/audio/transcriptions")
    }
    return URL(string: base + "/v1/audio/transcriptions")
  }

  /// True when the configuration is complete enough to send a message.
  public var isUsable: Bool {
    !model.trimmingCharacters(in: .whitespaces).isEmpty && baseURL.scheme != nil
  }
}
