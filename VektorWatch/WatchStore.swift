import Foundation
import Network
import VektorCore
import WatchKit

/// Everything the watch needs while it is the only device awake: cached conversations, the
/// gateway configuration, preferences, and one streaming request at a time.
@MainActor
final class WatchStore: ObservableObject {
  @Published private(set) var conversations: [ConversationSnapshot] = [] {
    didSet { rebuildSortedMessagesCache() }
  }
  @Published private(set) var gateways: [GatewayConfig] = []
  @Published private(set) var presets: [AssistantPreset] = AssistantPreset.defaultBuiltIns
  @Published var activeGatewayID: UUID?
  @Published var preferences: WatchPreferences = WatchPreferences()
  @Published private(set) var isStreaming = false
  @Published private(set) var isSearchingWeb = false
  @Published private(set) var streamingText = ""
  @Published private(set) var streamingReasoning = ""
  @Published private(set) var streamingReasoningDuration: Double?
  @Published private(set) var streamingMessageID: UUID?
  @Published private(set) var streamingConversationID: UUID?
  @Published private(set) var availableModels: [String] = []
  @Published private(set) var isLoadingModels = false
  /// Increments when an answer finishes successfully; drives the wrist haptic.
  @Published private(set) var completionTick = 0
  @Published private(set) var isNetworkAvailable = true
  @Published private(set) var isWaitingForNetwork = false
  @Published private(set) var lastSyncedAt: Date?
  @Published private(set) var isRecordingVoice = false
  @Published private(set) var isTranscribingVoice = false
  @Published private(set) var voiceRecordingSeconds = 0
  @Published var banner: String?
  @Published var modelPickerBanner: String?

  /// Bridge back to the phone. Set by `WatchAppModel` at launch.
  var sync: WatchSyncService?

  private let audioRecorder = AudioRecorder()
  private let backgroundActivity = WatchBackgroundActivity()
  private var voiceTimerTask: Task<Void, Never>?
  private var pendingSpeechRelays: [UUID: CheckedContinuation<String, Error>] = [:]

  private struct ClientCacheKey: Equatable {
    let gatewayID: UUID
    let pinningEnabled: Bool
    let hashes: [String]
  }

  private var cachedClient: (key: ClientCacheKey, client: ChatCompletionClient)?
  private var streamTask: Task<Void, Never>?
  private var activeStreamToken: UUID?
  private var modelLoadGeneration = 0

  /// Tokens that arrived before `.gateways` delivered their gateway config.
  private var pendingTokens: [UUID: String] = [:]
  /// Local-only unsynced conversation IDs so an authoritative `.index` doesn't delete them prematurely.
  private var localUnsyncedConversationIDs: Set<UUID> = []

  private struct DeletedEntry: Codable, Equatable {
    let id: UUID
    let deletedAt: Date
  }
  private var deletedEntries: [DeletedEntry] = []
  private var deletedIDSet: Set<UUID> = []

  private struct PendingSend: Codable {
    var conversationID: UUID
    var userMessageID: UUID
    var assistantMessageID: UUID
    var text: String
  }

  private var pendingSend: PendingSend?
  private var pendingRetryTask: Task<Void, Never>?
  private var persistCacheTask: Task<Void, Never>?
  private var pathMonitor: NWPathMonitor?

  private var sortedMessagesCache: [UUID: [ChatMessage]] = [:]

  private let cacheURL: URL
  private let defaults = UserDefaults.standard
  private let gatewaysKey = "vektor.watch.gateways.v1"
  private let presetsKey = "vektor.watch.presets.v1"
  private let tavilyKeychainAccount = "vektor-watch-tavily-key"
  private let activeGatewayKey = "vektor.watch.activeGateway"
  private let preferencesKey = "vektor.watch.preferences.v1"
  private let deletedConversationsKey = "vektor.watch.deletedEntries.v2"
  private let pendingSendKey = "vektor.watch.pendingSend"

  init() {
    let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    cacheURL = directory.appendingPathComponent("vektor-watch-conversations.json")
    loadCache()
    loadGateways()
    loadPresets()
    loadPreferences()
    loadDeletedConversations()
    loadPendingSend()
  }

  deinit {
    streamTask?.cancel()
    pendingRetryTask?.cancel()
    persistCacheTask?.cancel()
    voiceTimerTask?.cancel()
    pathMonitor?.cancel()
  }

  // MARK: - Voice dictation (Conduck-style Apple Speech Relay + Whisper fallback)

  func startVoiceDictation() {
    guard !isRecordingVoice, !isTranscribingVoice, !isStreaming else { return }
    banner = nil
    Task { @MainActor [weak self] in
      guard let self else { return }
      let granted = await self.audioRecorder.requestPermission()
      guard granted else {
        self.banner = AudioRecorder.RecorderError.permissionDenied.localizedDescription
        return
      }
      do {
        _ = try self.audioRecorder.start()
        self.isRecordingVoice = true
        self.voiceRecordingSeconds = 0
        if self.preferences.hapticsEnabled {
          WKInterfaceDevice.current().play(.start)
        }
        self.voiceTimerTask?.cancel()
        self.voiceTimerTask = Task { @MainActor [weak self] in
          while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, !Task.isCancelled, self.isRecordingVoice else { return }
            self.voiceRecordingSeconds += 1
          }
        }
      } catch {
        self.banner = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      }
    }
  }

  func cancelVoiceDictation() {
    voiceTimerTask?.cancel()
    voiceTimerTask = nil
    audioRecorder.cancel()
    isRecordingVoice = false
    voiceRecordingSeconds = 0
  }

  func stopVoiceDictation() async -> String? {
    guard isRecordingVoice else { return nil }
    voiceTimerTask?.cancel()
    voiceTimerTask = nil
    isRecordingVoice = false
    voiceRecordingSeconds = 0

    if preferences.hapticsEnabled {
      WKInterfaceDevice.current().play(.click)
    }

    let recording: AudioRecorder.Recording
    do {
      recording = try audioRecorder.stop()
    } catch {
      banner = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      return nil
    }

    isTranscribingVoice = true
    defer {
      isTranscribingVoice = false
      try? FileManager.default.removeItem(at: recording.url)
    }

    let locale = preferences.dictationLocale.isEmpty ? "ru-RU" : preferences.dictationLocale

    // Primary path: Apple Speech Relay via paired iPhone (works in Russian without Whisper API key).
    if let sync, sync.isReachable, let audioData = try? Data(contentsOf: recording.url) {
      do {
        let text = try await relaySpeechToPhone(audioData: audioData, locale: locale, sync: sync)
        if !text.isEmpty { return text }
      } catch {
        // Fall through to gateway Whisper if configured; otherwise surface relay error.
        if let fallback = try? await transcribeViaGateway(url: recording.url), !fallback.isEmpty {
          return fallback
        }
        banner = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return nil
      }
    }

    // Standalone fallback: gateway Whisper / Mistral / Groq endpoint when iPhone is out of reach.
    do {
      let text = try await transcribeViaGateway(url: recording.url)
      return text
    } catch {
      banner = (error as? LocalizedError)?.errorDescription ?? "Нет связи с iPhone для распознавания речи."
      return nil
    }
  }

  private enum SpeechRelayError: Error, LocalizedError {
    case timeout
    case phoneError(String)

    var errorDescription: String? {
      switch self {
      case .timeout:
        return "iPhone не ответил на распознавание речи."
      case .phoneError(let message):
        return message
      }
    }
  }

  private func storeSpeechRelayContinuation(_ continuation: CheckedContinuation<String, Error>, for requestID: UUID) {
    pendingSpeechRelays[requestID] = continuation
  }

  private func relaySpeechToPhone(audioData: Data, locale: String, sync: WatchSyncService) async throws -> String {
    let requestID = UUID()
    return try await withCheckedThrowingContinuation { continuation in
      self.storeSpeechRelayContinuation(continuation, for: requestID)
      sync.sendSpeechRelayRequest(requestID: requestID, audioData: audioData, locale: locale)
      Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 25_000_000_000)
        guard let self, let pending = self.pendingSpeechRelays.removeValue(forKey: requestID) else { return }
        pending.resume(throwing: SpeechRelayError.timeout)
      }
    }
  }

  private func transcribeViaGateway(url: URL) async throws -> String {
    guard let gateway = activeGateway,
          gateway.speechProvider != .device,
          gateway.transcriptionURL != nil,
          let token = token(for: gateway), !token.isEmpty else {
      throw SpeechRelayError.phoneError("Подключите iPhone для диктовки или настройте Whisper-шлюз.")
    }
    let pinning: PinningConfiguration?
    if gateway.requiresCertificatePinning {
      let config = PinningConfiguration.fromUserInput(gateway.pinnedCertificateHashes.joined(separator: "\n"))
      pinning = config.isEnabled ? config : nil
    } else {
      pinning = nil
    }
    let client = TranscriptionClient(pinning: pinning)
    return try await client.transcribe(audioURL: url, gateway: gateway, token: token)
  }

  func activate() {
    startNetworkMonitor()
    if pendingSend != nil {
      flushPending()
      schedulePendingRetry()
    }
  }

  // MARK: - Pinning-aware client

  var hasTavilyAPIKey: Bool {
    KeychainStore.hasToken(account: tavilyKeychainAccount)
  }

  func tavilyAPIKey() -> String? {
    KeychainStore.token(account: tavilyKeychainAccount)
  }

  var activePreset: AssistantPreset? {
    if let id = preferences.activePresetID, let match = presets.first(where: { $0.id == id }) {
      return match
    }
    return presets.first
  }

  func effectiveSystemPrompt(for gateway: GatewayConfig, isVoiceCall: Bool = false) -> String {
    var parts: [String] = []
    let base = gateway.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    if !base.isEmpty { parts.append(base) }

    let presetPrompt = (activePreset?.systemPrompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if !presetPrompt.isEmpty { parts.append(presetPrompt) }

    if isVoiceCall {
      parts.append("Ты разговариваешь с пользователем в голосовом звонке на Apple Watch. Отвечай коротко, естественно, без Markdown-разметки и списков — 1–3 живых предложения.")
    } else if preferences.conciseWatchAnswers {
      parts.append("Отвечай максимально сжато для экрана Apple Watch: 2–4 коротких предложения, без лишней воды.")
    }
    return parts.joined(separator: "\n\n")
  }

  /// Transcribes an already-recorded `.m4a` file (used by both thread dictation and Call mode).
  func transcribeRecordedFile(url: URL) async throws -> String {
    let locale = preferences.dictationLocale.isEmpty ? "ru-RU" : preferences.dictationLocale
    if let sync, sync.isReachable, let audioData = try? Data(contentsOf: url) {
      do {
        let text = try await relaySpeechToPhone(audioData: audioData, locale: locale, sync: sync)
        if !text.isEmpty { return text }
      } catch {
        if let fallback = try? await transcribeViaGateway(url: url), !fallback.isEmpty {
          return fallback
        }
        throw error
      }
    }
    return try await transcribeViaGateway(url: url)
  }

  /// Sends one voice-call turn, saves it to the conversation, and returns the spoken reply text.
  func performCallTurn(_ userText: String, in conversationID: UUID) async throws -> String {
    let trimmed = userText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    guard let gateway = activeGateway, gateway.isUsable else {
      throw ChatStreamError.invalidGatewayURL
    }
    guard let token = token(for: gateway), !token.isEmpty else {
      throw ChatStreamError.missingToken
    }

    let now = Date()
    var conversation = conversation(id: conversationID) ?? ConversationSnapshot(
      id: conversationID,
      title: "Голосовой звонок",
      updatedAt: now,
      messages: []
    )
    let userMessage = ChatMessage(role: .user, text: trimmed, createdAt: now, updatedAt: now)
    conversation.messages.append(userMessage)
    conversation.updatedAt = now
    if conversation.title == "Новый чат" || conversation.title == "New chat" {
      conversation.title = String(trimmed.prefix(32))
    }
    localUnsyncedConversationIDs.insert(conversationID)
    upsert(conversation)
    sync?.shareMessage(userMessage, conversationID: conversationID)

    var effectiveGateway = gateway
    effectiveGateway.systemPrompt = effectiveSystemPrompt(for: gateway, isVoiceCall: true)

    var history = messages(for: conversationID)
    var foundSources: [SearchSource] = []
    if preferences.webSearchEnabled, let tavilyKey = tavilyAPIKey(), !tavilyKey.isEmpty,
       let lastIdx = history.lastIndex(where: { $0.role == .user }) {
      if let result = try? await TavilySearchClient().search(query: trimmed, apiKey: tavilyKey, maxResults: 3),
         !result.sources.isEmpty {
        foundSources = result.sources
        history[lastIdx].text = result.formattedContext(maxSnippetLength: 220) + "\n\nВопрос: " + trimmed
      }
    }

    let fitted = ChatContextBuilder.fit(history, limit: 8_000, reserveForAnswer: effectiveGateway.maxTokens)
    let client = chatClient(for: effectiveGateway)
    let reply = try await client.sendOnce(gateway: effectiveGateway, token: token, messages: fitted.messages)

    let assistantMessage = ChatMessage(
      role: .assistant,
      text: reply,
      createdAt: Date(),
      updatedAt: Date(),
      status: .complete,
      sources: foundSources,
      gatewayID: gateway.id,
      model: gateway.model
    )
    append(assistantMessage, to: conversationID)
    schedulePersistCache()
    sync?.shareMessage(assistantMessage, conversationID: conversationID)
    return reply
  }

  private func loadPresets() {
    if let data = defaults.data(forKey: presetsKey),
       let decoded = try? JSONDecoder().decode([AssistantPreset].self, from: data),
       !decoded.isEmpty {
      presets = decoded
    } else {
      presets = AssistantPreset.defaultBuiltIns
    }
  }

  private func persistPresetsCache() {
    if let data = try? JSONEncoder().encode(presets) {
      defaults.set(data, forKey: presetsKey)
    }
  }

  private func chatClient(for gateway: GatewayConfig) -> ChatCompletionClient {
    let key = ClientCacheKey(
      gatewayID: gateway.id,
      pinningEnabled: gateway.requiresCertificatePinning,
      hashes: gateway.pinnedCertificateHashes
    )
    if let cached = cachedClient, cached.key == key {
      return cached.client
    }
    cachedClient?.client.invalidate()
    let pinning: PinningConfiguration?
    if gateway.requiresCertificatePinning {
      let config = PinningConfiguration.fromUserInput(gateway.pinnedCertificateHashes.joined(separator: "\n"))
      pinning = config.isEnabled ? config : nil
    } else {
      pinning = nil
    }
    let client = ChatCompletionClient(pinning: pinning)
    cachedClient = (key, client)
    return client
  }

  // MARK: - Derived state

  var activeGateway: GatewayConfig? {
    if let activeGatewayID, let match = gateways.first(where: { $0.id == activeGatewayID }) {
      return match
    }
    return gateways.first
  }

  var latestConversationID: UUID? {
    conversations.first?.id
  }

  var hasToken: Bool {
    guard let gateway = activeGateway else { return false }
    return KeychainStore.hasToken(account: gateway.keychainAccount)
  }

  func conversation(id: UUID) -> ConversationSnapshot? {
    conversations.first { $0.id == id }
  }

  func messages(for conversationID: UUID) -> [ChatMessage] {
    sortedMessagesCache[conversationID] ?? []
  }

  private func rebuildSortedMessagesCache() {
    var cache: [UUID: [ChatMessage]] = [:]
    cache.reserveCapacity(conversations.count)
    for conv in conversations {
      cache[conv.id] = conv.messages.sorted { $0.createdAt < $1.createdAt }
    }
    sortedMessagesCache = cache
  }

  func token(for gateway: GatewayConfig) -> String? {
    KeychainStore.token(account: gateway.keychainAccount)
  }

  // MARK: - Preferences

  func updatePreferences(_ mutate: (inout WatchPreferences) -> Void) {
    mutate(&preferences)
    preferences.updatedAt = Date()
    persistPreferences()
    sync?.shareWatchPreferences(preferences)
  }

  private func loadPreferences() {
    if let data = defaults.data(forKey: preferencesKey),
       let decoded = try? JSONDecoder().decode(WatchPreferences.self, from: data) {
      preferences = decoded
    }
  }

  private func persistPreferences() {
    if let data = try? JSONEncoder().encode(preferences) {
      defaults.set(data, forKey: preferencesKey)
    }
  }

  // MARK: - Gateway and model selection

  func selectGateway(_ identifier: UUID) {
    guard gateways.contains(where: { $0.id == identifier }) else { return }
    guard activeGatewayID != identifier else { return }
    activeGatewayID = identifier
    defaults.set(identifier.uuidString, forKey: activeGatewayKey)
    availableModels = []
    modelPickerBanner = nil
    sync?.adoptGateway(identifier)
  }

  func selectModel(_ model: String) {
    let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let gateway = activeGateway,
          let index = gateways.firstIndex(where: { $0.id == gateway.id }),
          gateways[index].model != trimmed else { return }
    gateways[index].model = trimmed
    persistGatewaysCache()
    sync?.adoptModel(trimmed, gatewayID: gateway.id)
  }

  func loadModels() async {
    guard let gateway = activeGateway, let token = token(for: gateway), !token.isEmpty else {
      modelPickerBanner = "Откройте Vektor на iPhone, чтобы передать токен."
      return
    }
    modelLoadGeneration += 1
    let generation = modelLoadGeneration
    isLoadingModels = true
    modelPickerBanner = nil
    defer {
      if generation == modelLoadGeneration {
        isLoadingModels = false
      }
    }
    do {
      let client = chatClient(for: gateway)
      let models = try await client.listModels(gateway: gateway, token: token)
      guard generation == modelLoadGeneration, activeGateway?.id == gateway.id else { return }
      availableModels = models
      if models.isEmpty {
        modelPickerBanner = "Шлюз не вернул список моделей."
      }
    } catch {
      guard generation == modelLoadGeneration else { return }
      modelPickerBanner = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
  }

  // MARK: - Sending

  @discardableResult
  func send(_ text: String, in conversationID: UUID) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    guard !isStreaming else {
      banner = "Дождитесь завершения текущего ответа."
      return false
    }
    guard pendingSend == nil else {
      banner = "Предыдущий вопрос ждёт сеть."
      return false
    }
    guard let gateway = activeGateway, gateway.isUsable else {
      banner = "Настройте шлюз на iPhone."
      return false
    }
    guard let token = token(for: gateway), !token.isEmpty else {
      banner = "Откройте Vektor на iPhone, чтобы передать токен."
      return false
    }

    let now = Date()
    var conversation = conversation(id: conversationID) ?? ConversationSnapshot(
      id: conversationID,
      title: "Новый чат",
      updatedAt: now,
      messages: []
    )

    let userMessage = ChatMessage(role: .user, text: trimmed, createdAt: now, updatedAt: now)
    let assistantMessage = ChatMessage(
      role: .assistant,
      text: "",
      createdAt: now.addingTimeInterval(0.001),
      updatedAt: now.addingTimeInterval(0.001),
      status: .streaming,
      gatewayID: gateway.id,
      model: gateway.model
    )
    conversation.messages.append(userMessage)
    conversation.messages.append(assistantMessage)
    conversation.updatedAt = assistantMessage.updatedAt
    if conversation.title == "New chat" || conversation.title == "Новый чат" || conversation.title.isEmpty {
      conversation.title = String(trimmed.prefix(32))
    }
    localUnsyncedConversationIDs.insert(conversationID)
    upsert(conversation)
    schedulePersistCache()
    sync?.shareMessage(userMessage, conversationID: conversationID)

    startStreaming(
      conversationID: conversationID,
      userMessageID: userMessage.id,
      assistantMessageID: assistantMessage.id,
      text: trimmed
    )
    return true
  }

  private func startStreaming(
    conversationID: UUID,
    userMessageID: UUID,
    assistantMessageID: UUID,
    text: String
  ) {
    guard let gateway = activeGateway, gateway.isUsable else {
      banner = "Настройте шлюз на iPhone."
      markFailed(assistantMessageID, in: conversationID, message: banner ?? "Настройте шлюз.")
      return
    }
    guard let token = token(for: gateway), !token.isEmpty else {
      banner = "Откройте Vektor на iPhone, чтобы передать токен."
      markFailed(assistantMessageID, in: conversationID, message: banner ?? "Нет токена.")
      return
    }
    guard conversation(id: conversationID) != nil,
          messages(for: conversationID).contains(where: { $0.id == assistantMessageID }) else {
      return
    }

    var effectiveGateway = gateway
    effectiveGateway.systemPrompt = effectiveSystemPrompt(for: gateway, isVoiceCall: false)

    let history = messages(for: conversationID).filter { $0.id != assistantMessageID }
    let fitted = ChatContextBuilder.fit(
      history,
      limit: 32_000,
      reserveForAnswer: effectiveGateway.maxTokens
    )

    mutateMessage(id: assistantMessageID, in: conversationID) { message in
      message.text = ""
      message.reasoning = nil
      message.reasoningDuration = nil
      message.status = .streaming
      message.failureMessage = nil
      message.sources = []
      message.gatewayID = effectiveGateway.id
      message.model = effectiveGateway.model
      message.bumpVersion()
    }
    schedulePersistCache()

    streamTask?.cancel()
    let generation = UUID()
    activeStreamToken = generation

    streamingMessageID = assistantMessageID
    streamingConversationID = conversationID
    streamingText = ""
    streamingReasoning = ""
    streamingReasoningDuration = nil
    isStreaming = true
    isWaitingForNetwork = false
    banner = nil
    backgroundActivity.begin()

    let client = chatClient(for: effectiveGateway)
    let wantsWebSearch = preferences.webSearchEnabled
    let tavilyKey = tavilyAPIKey()

    streamTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.activeStreamToken == generation {
          self.backgroundActivity.end()
        }
      }
      var attempt = 0
      var useTools = wantsWebSearch && !(tavilyKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      var didRunToolRound = false
      var extraWireMessages: [ChatCompletionRequest.Message] = []

      while true {
        let throttler = StreamDeltaThrottler(interval: 0.08)
        let reasoningThrottler = StreamDeltaThrottler(interval: 0.14)
        var thinkSplitter = ThinkTagSplitter()
        var reasoningStart: Date?
        var toolAccumulator = ToolCallAccumulator()
        var receivedText = false
        do {
          let stream = try client.stream(
            gateway: effectiveGateway,
            token: token,
            messages: fitted.messages,
            enableWebSearchTool: useTools,
            extraWireMessages: extraWireMessages
          )
          for try await chunk in stream {
            if Task.isCancelled { break }
            if !chunk.toolCallDeltas.isEmpty {
              toolAccumulator.append(chunk.toolCallDeltas)
            }
            var incomingReasoning = chunk.reasoningDelta
            var incomingContent = ""
            if !chunk.delta.isEmpty {
              let split = thinkSplitter.push(chunk.delta)
              if !split.reasoning.isEmpty { incomingReasoning += split.reasoning }
              incomingContent = split.content
            }
            if !incomingReasoning.isEmpty {
              receivedText = true
              if reasoningStart == nil { reasoningStart = Date() }
              if let rUpdated = reasoningThrottler.append(incomingReasoning) {
                if self.activeStreamToken == generation {
                  self.streamingReasoning = rUpdated
                }
              }
            }
            if !incomingContent.isEmpty {
              receivedText = true
              if let start = reasoningStart, self.streamingReasoningDuration == nil {
                self.streamingReasoningDuration = Date().timeIntervalSince(start)
                let flushedR = reasoningThrottler.flush()
                if !flushedR.isEmpty, self.activeStreamToken == generation {
                  self.streamingReasoning = flushedR
                }
              }
              if let updated = throttler.append(incomingContent) {
                if self.activeStreamToken == generation {
                  self.streamingText = updated
                }
              }
            }
            if chunk.isFinal { break }
          }

          guard self.activeStreamToken == generation else { return }

          let tail = thinkSplitter.flush()
          if !tail.reasoning.isEmpty {
            if reasoningStart == nil { reasoningStart = Date() }
            _ = reasoningThrottler.append(tail.reasoning)
          }
          if !tail.content.isEmpty {
            _ = throttler.append(tail.content)
          }
          let flushedReasoning = reasoningThrottler.flush()
          if !flushedReasoning.isEmpty {
            self.streamingReasoning = flushedReasoning
            if let start = reasoningStart, self.streamingReasoningDuration == nil {
              self.streamingReasoningDuration = Date().timeIntervalSince(start)
            }
          }

          if !Task.isCancelled, !didRunToolRound, !toolAccumulator.isEmpty, let tavilyKey {
            let calls = toolAccumulator.completed()
            if !calls.isEmpty {
              self.isSearchingWeb = true
              var assistantToolPayloads: [ChatCompletionRequest.Message.ToolCallPayload] = []
              var toolResultMessages: [ChatCompletionRequest.Message] = []
              var allSources: [SearchSource] = []

              for call in calls {
                assistantToolPayloads.append(.init(id: call.id, name: call.name, arguments: call.arguments))
                let query = call.parsedQuery ?? fitted.messages.last(where: { $0.role == .user })?.text ?? ""
                do {
                  let searchResult = try await TavilySearchClient().search(query: query, apiKey: tavilyKey, maxResults: 3)
                  allSources.append(contentsOf: searchResult.sources)
                  let content = searchResult.sources.isEmpty
                    ? "Поиск не вернул результатов."
                    : searchResult.formattedContext(maxSnippetLength: 220)
                  toolResultMessages.append(.init(role: "tool", content: .text(content), toolCallID: call.id))
                } catch {
                  let errText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                  toolResultMessages.append(.init(role: "tool", content: .text("Ошибка поиска: \(errText)"), toolCallID: call.id))
                }
              }

              self.isSearchingWeb = false
              guard self.activeStreamToken == generation, !Task.isCancelled else { return }
              if !allSources.isEmpty {
                self.mutateMessage(id: assistantMessageID, in: conversationID) { msg in
                  msg.sources = allSources
                }
              }
              extraWireMessages = [
                .init(role: "assistant", content: nil, toolCalls: assistantToolPayloads)
              ] + toolResultMessages
              didRunToolRound = true
              useTools = false
              continue
            }
          }

          let finalText = throttler.flush()
          if Task.isCancelled {
            self.finishStreaming(generation: generation, status: .stopped, fallback: finalText)
          } else if attempt == 0,
                    !receivedText,
                    finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            attempt = 1
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled || self.activeStreamToken != generation {
              if self.activeStreamToken == generation {
                self.finishStreaming(generation: generation, status: .stopped, fallback: finalText)
              }
              return
            }
            continue
          } else {
            self.finishStreaming(generation: generation, status: .complete, fallback: finalText)
          }
          break
        } catch {
          self.isSearchingWeb = false
          guard self.activeStreamToken == generation else { return }

          if Task.isCancelled || error is CancellationError {
            self.finishStreaming(generation: generation, status: .stopped, fallback: throttler.flush())
            break
          }

          if useTools, !receivedText,
             case ChatStreamError.httpStatus(let code, _) = error,
             (code == 400 || code == 422) {
            useTools = false
            continue
          }

          if attempt == 0, !receivedText, StreamRetryPolicy.isTransient(error) {
            attempt = 1
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled || self.activeStreamToken != generation {
              if self.activeStreamToken == generation {
                self.finishStreaming(generation: generation, status: .stopped, fallback: throttler.flush())
              }
              return
            }
            continue
          }

          if !receivedText, StreamRetryPolicy.isOffline(error) {
            self.isStreaming = false
            self.streamingMessageID = nil
            self.streamingConversationID = nil
            self.streamingText = ""
            self.queuePending(
              conversationID: conversationID,
              userMessageID: userMessageID,
              assistantMessageID: assistantMessageID,
              text: text
            )
            break
          }

          self.finishStreaming(
            generation: generation,
            status: .failed,
            fallback: throttler.flush(),
            failure: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
          )
          break
        }
      }

      if self.activeStreamToken == generation {
        self.streamTask = nil
      }
    }
  }

  func stop() {
    streamTask?.cancel()
  }

  /// Re-streams into the existing assistant message ID so the phone never gets duplicate turns.
  func retry(conversationID: UUID) {
    if pendingSend != nil {
      retryPending()
      return
    }
    guard !isStreaming else { return }
    let sorted = messages(for: conversationID)
    guard let lastUser = sorted.last(where: { $0.role == .user }),
          !lastUser.text.isEmpty else { return }

    if let lastAssistant = sorted.last, lastAssistant.role == .assistant {
      startStreaming(
        conversationID: conversationID,
        userMessageID: lastUser.id,
        assistantMessageID: lastAssistant.id,
        text: lastUser.text
      )
    } else {
      send(lastUser.text, in: conversationID)
    }
  }

  private func finishStreaming(
    generation: UUID,
    status: MessageStatus,
    fallback: String,
    failure: String? = nil
  ) {
    guard activeStreamToken == generation else { return }
    let text = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedStatus: MessageStatus = (status == .complete && text.isEmpty) ? .failed : status
    if let messageID = streamingMessageID, let conversationID = streamingConversationID {
      let savedReasoning = streamingReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : streamingReasoning
      let savedDuration = streamingReasoningDuration
      mutateMessage(id: messageID, in: conversationID) { message in
        message.text = fallback
        if let savedReasoning {
          message.reasoning = savedReasoning
          message.reasoningDuration = savedDuration
        }
        message.status = resolvedStatus
        message.failureMessage = resolvedStatus == .failed ? (failure ?? ChatStreamError.emptyAnswer.localizedDescription) : nil
        message.bumpVersion()
      }
      if let message = conversation(id: conversationID)?.messages.first(where: { $0.id == messageID }) {
        sync?.shareMessage(message, conversationID: conversationID)
      }
    }
    isStreaming = false
    streamingMessageID = nil
    streamingConversationID = nil
    streamingText = ""
    streamingReasoning = ""
    streamingReasoningDuration = nil
    if resolvedStatus == .complete {
      completionTick += 1
      if preferences.hapticsEnabled {
        WKInterfaceDevice.current().play(.notification)
      }
    }
    schedulePersistCache()
  }

  // MARK: - Offline queue

  var pendingQuestion: String? { pendingSend?.text }

  func retryPending() {
    flushPending()
  }

  private func queuePending(
    conversationID: UUID,
    userMessageID: UUID,
    assistantMessageID: UUID,
    text: String
  ) {
    pendingSend = PendingSend(
      conversationID: conversationID,
      userMessageID: userMessageID,
      assistantMessageID: assistantMessageID,
      text: text
    )
    persistPendingSend()
    isWaitingForNetwork = true
    mutateMessage(id: assistantMessageID, in: conversationID) { message in
      message.status = .pending
      message.failureMessage = "Ожидание сети…"
      message.bumpVersion()
    }
    schedulePersistCache()
    schedulePendingRetry()
  }

  private func schedulePendingRetry() {
    pendingRetryTask?.cancel()
    pendingRetryTask = Task { [weak self] in
      var delay: UInt64 = 4_000_000_000
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: delay)
        guard let self, !Task.isCancelled else { return }
        guard self.pendingSend != nil else { return }
        if !self.isStreaming {
          self.flushPending()
        }
        if self.pendingSend == nil { return }
        delay = min(delay * 2, 60_000_000_000)
      }
    }
  }

  private func flushPending() {
    guard !isStreaming, let pending = pendingSend else { return }

    guard conversation(id: pending.conversationID) != nil,
          messages(for: pending.conversationID).contains(where: { $0.id == pending.assistantMessageID })
    else {
      pendingSend = nil
      persistPendingSend()
      isWaitingForNetwork = false
      return
    }

    pendingRetryTask?.cancel()
    pendingRetryTask = nil
    pendingSend = nil
    persistPendingSend()
    isWaitingForNetwork = false
    startStreaming(
      conversationID: pending.conversationID,
      userMessageID: pending.userMessageID,
      assistantMessageID: pending.assistantMessageID,
      text: pending.text
    )
  }

  private func loadPendingSend() {
    if let data = defaults.data(forKey: pendingSendKey),
       let decoded = try? JSONDecoder().decode(PendingSend.self, from: data) {
      pendingSend = decoded
    }
    isWaitingForNetwork = pendingSend != nil
  }

  private func persistPendingSend() {
    if let pendingSend, let data = try? JSONEncoder().encode(pendingSend) {
      defaults.set(data, forKey: pendingSendKey)
    } else {
      defaults.removeObject(forKey: pendingSendKey)
    }
  }

  private func markFailed(_ messageID: UUID, in conversationID: UUID, message: String) {
    mutateMessage(id: messageID, in: conversationID) { existing in
      existing.status = .failed
      existing.failureMessage = message
      existing.bumpVersion()
    }
    schedulePersistCache()
  }

  // MARK: - Connectivity

  private func startNetworkMonitor() {
    guard pathMonitor == nil else { return }
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.isNetworkAvailable = path.status == .satisfied
        if self.isNetworkAvailable {
          self.flushPending()
        }
      }
    }
    monitor.start(queue: DispatchQueue(label: "vektor.watch.network"))
    pathMonitor = monitor
  }

  // MARK: - Sync

  func apply(_ envelope: SyncEnvelope) {
    switch envelope {
    case .gateways(let incoming):
      gateways = incoming
      availableModels = []
      persistGatewaysCache()
      // Apply any tokens that arrived before `.gateways`.
      for gateway in incoming {
        if let pending = pendingTokens.removeValue(forKey: gateway.id) {
          try? KeychainStore.save(token: pending, account: gateway.keychainAccount)
        }
      }
      if activeGatewayID == nil || !incoming.contains(where: { $0.id == activeGatewayID }) {
        activeGatewayID = incoming.first?.id
        defaults.set(activeGatewayID?.uuidString, forKey: activeGatewayKey)
      }

    case .activeGateway(let identifier):
      if gateways.isEmpty || gateways.contains(where: { $0.id == identifier }) {
        activeGatewayID = identifier
        defaults.set(identifier.uuidString, forKey: activeGatewayKey)
      }

    case .token(let gatewayID, let token):
      if let gateway = gateways.first(where: { $0.id == gatewayID }) {
        try? KeychainStore.save(token: token, account: gateway.keychainAccount)
        pendingTokens.removeValue(forKey: gatewayID)
      } else {
        // Buffer until `.gateways` delivers the keychainAccount.
        pendingTokens[gatewayID] = token
      }

    case .revokeToken(let gatewayID):
      if let gatewayID {
        pendingTokens.removeValue(forKey: gatewayID)
        if let gateway = gateways.first(where: { $0.id == gatewayID }) {
          KeychainStore.delete(account: gateway.keychainAccount)
        }
      } else {
        pendingTokens.removeAll()
        for gateway in gateways {
          KeychainStore.delete(account: gateway.keychainAccount)
        }
        KeychainStore.delete(account: tavilyKeychainAccount)
      }

    case .presets(let incoming):
      if !incoming.isEmpty {
        presets = incoming
        persistPresetsCache()
      }

    case .tavilyKey(let key):
      if let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        _ = try? KeychainStore.save(token: key, account: tavilyKeychainAccount)
      } else {
        KeychainStore.delete(account: tavilyKeychainAccount)
      }

    case .watchPreferences(let incoming):
      if incoming.updatedAt > preferences.updatedAt {
        preferences = incoming
        persistPreferences()
      }

    case .snapshot(let snapshot):
      guard !deletedIDSet.contains(snapshot.id) else { break }
      localUnsyncedConversationIDs.remove(snapshot.id)
      merge(snapshot)
      schedulePersistCache()

    case .index(let summaries):
      rebuildFromIndex(summaries.filter { !deletedIDSet.contains($0.id) })
      schedulePersistCache()

    case .message(let conversationID, let message):
      guard !deletedIDSet.contains(conversationID) else { break }
      localUnsyncedConversationIDs.remove(conversationID)
      if conversation(id: conversationID) == nil {
        upsert(ConversationSnapshot(id: conversationID, title: "Чат", updatedAt: message.updatedAt, messages: []))
      }
      if conversation(id: conversationID)?.messages.contains(where: { $0.id == message.id }) == true {
        mergeMessage(message, conversationID: conversationID)
      } else {
        append(message, to: conversationID)
      }
      schedulePersistCache()

    case .deletedConversation(let identifier):
      applyRemoteDelete(identifier)

    case .deletedAllConversations:
      applyRemoteDeleteAll()

    case .speechRelayReply(let requestID, let text, let errorMessage):
      if let continuation = pendingSpeechRelays.removeValue(forKey: requestID) {
        if let text, !text.isEmpty {
          continuation.resume(returning: text)
        } else {
          continuation.resume(throwing: SpeechRelayError.phoneError(errorMessage ?? "Речь не распознана."))
        }
      }

    case .requestRefresh, .requestConversation, .adoptedActiveGateway, .adoptedModel, .speechRelayRequest:
      break
    }
    lastSyncedAt = Date()
  }

  /// Authoritative index from the phone: adds missing rows, updates titles/timestamps,
  /// and removes chats that were deleted on the phone (preserving local unsynced/streaming/pending ones).
  private func rebuildFromIndex(_ summaries: [ConversationSummary]) {
    let summaryIDs = Set(summaries.map(\.id))
    for id in summaryIDs {
      localUnsyncedConversationIDs.remove(id)
    }

    // Remove watch chats no longer present on the phone, unless locally active/unsynced.
    conversations.removeAll { conv in
      if summaryIDs.contains(conv.id) { return false }
      if conv.id == streamingConversationID { return false }
      if conv.id == pendingSend?.conversationID { return false }
      if localUnsyncedConversationIDs.contains(conv.id) { return false }
      return true
    }

    var byID = Dictionary(uniqueKeysWithValues: conversations.enumerated().map { ($1.id, $0) })
    for summary in summaries {
      if let idx = byID[summary.id] {
        if summary.title != "New chat" && summary.title != "Новый чат" && !summary.title.isEmpty {
          conversations[idx].title = summary.title
        }
        conversations[idx].updatedAt = max(conversations[idx].updatedAt, summary.updatedAt)
      } else {
        conversations.append(
          ConversationSnapshot(id: summary.id, title: summary.title, updatedAt: summary.updatedAt, messages: [])
        )
        byID[summary.id] = conversations.count - 1
      }
    }
    conversations.sort { $0.updatedAt > $1.updatedAt }
  }

  func requestSnapshot(for conversationID: UUID) {
    guard !localUnsyncedConversationIDs.contains(conversationID) else { return }
    sync?.requestConversation(conversationID)
  }

  // MARK: - Deletion

  func deleteConversation(_ identifier: UUID) {
    removeConversationLocally(identifier, recordTombstone: true)
    sync?.deleteConversation(identifier)
  }

  func deleteAllConversations() {
    let identifiers = conversations.map(\.id)
    if let streamingConversationID, identifiers.contains(streamingConversationID) {
      stop()
    }
    conversations.removeAll()
    localUnsyncedConversationIDs.removeAll()
    clearPendingSend()
    let now = Date()
    for id in identifiers {
      recordTombstone(id, at: now)
    }
    persistDeletedConversations()
    schedulePersistCache()
    sync?.deleteAllConversations()
  }

  private func applyRemoteDelete(_ identifier: UUID) {
    removeConversationLocally(identifier, recordTombstone: false)
  }

  private func applyRemoteDeleteAll() {
    if isStreaming { stop() }
    conversations.removeAll()
    localUnsyncedConversationIDs.removeAll()
    clearPendingSend()
    schedulePersistCache()
  }

  private func removeConversationLocally(_ identifier: UUID, recordTombstone shouldRecord: Bool) {
    if streamingConversationID == identifier {
      stop()
    }
    if pendingSend?.conversationID == identifier {
      clearPendingSend()
    }
    conversations.removeAll { $0.id == identifier }
    localUnsyncedConversationIDs.remove(identifier)
    if shouldRecord {
      recordTombstone(identifier, at: Date())
      persistDeletedConversations()
    }
    schedulePersistCache()
  }

  private func clearPendingSend() {
    pendingSend = nil
    persistPendingSend()
    isWaitingForNetwork = false
    pendingRetryTask?.cancel()
    pendingRetryTask = nil
  }

  private func recordTombstone(_ id: UUID, at date: Date) {
    if deletedIDSet.insert(id).inserted {
      deletedEntries.append(DeletedEntry(id: id, deletedAt: date))
    }
  }

  private func loadDeletedConversations() {
    if let data = defaults.data(forKey: deletedConversationsKey),
       let decoded = try? JSONDecoder().decode([DeletedEntry].self, from: data) {
      deletedEntries = decoded.sorted { $0.deletedAt < $1.deletedAt }
      deletedIDSet = Set(deletedEntries.map(\.id))
    }
  }

  private func persistDeletedConversations() {
    if deletedEntries.count > 500 {
      deletedEntries = Array(deletedEntries.suffix(500))
      deletedIDSet = Set(deletedEntries.map(\.id))
    }
    if let data = try? JSONEncoder().encode(deletedEntries) {
      defaults.set(data, forKey: deletedConversationsKey)
    }
  }

  // MARK: - Cache primitives

  private func upsert(_ snapshot: ConversationSnapshot) {
    if let index = conversations.firstIndex(where: { $0.id == snapshot.id }) {
      conversations[index] = snapshot
    } else {
      conversations.append(snapshot)
    }
    conversations.sort { $0.updatedAt > $1.updatedAt }
  }

  private func merge(_ snapshot: ConversationSnapshot) {
    if conversation(id: snapshot.id) == nil {
      upsert(snapshot)
      return
    }
    for message in snapshot.messages {
      if conversation(id: snapshot.id)?.messages.contains(where: { $0.id == message.id }) == true {
        mergeMessage(message, conversationID: snapshot.id)
      } else {
        append(message, to: snapshot.id)
      }
    }
    guard let index = conversations.firstIndex(where: { $0.id == snapshot.id }) else { return }
    if snapshot.title != "New chat" && snapshot.title != "Новый чат" && !snapshot.title.isEmpty && snapshot.title != "Chat" {
      conversations[index].title = snapshot.title
    }
    let maxMsgDate = conversations[index].messages.map(\.updatedAt).max()
    conversations[index].updatedAt = max(conversations[index].updatedAt, maxMsgDate ?? snapshot.updatedAt)
    conversations.sort { $0.updatedAt > $1.updatedAt }
  }

  private func mergeMessage(_ incoming: ChatMessage, conversationID: UUID) {
    guard let conversationIndex = conversations.firstIndex(where: { $0.id == conversationID }),
          let messageIndex = conversations[conversationIndex].messages.firstIndex(where: { $0.id == incoming.id })
    else { return }

    // Never overwrite the actively streaming message in memory.
    if isStreaming && streamingMessageID == incoming.id { return }

    let local = conversations[conversationIndex].messages[messageIndex]
    guard ChatMessage.shouldReplace(existing: local, with: incoming) else { return }

    var merged = incoming
    if merged.gatewayID == nil { merged.gatewayID = local.gatewayID }
    if merged.model == nil { merged.model = local.model }
    conversations[conversationIndex].messages[messageIndex] = merged
    let maxDate = conversations[conversationIndex].messages.map(\.updatedAt).max() ?? merged.updatedAt
    conversations[conversationIndex].updatedAt = max(conversations[conversationIndex].updatedAt, maxDate)
    conversations.sort { $0.updatedAt > $1.updatedAt }
    schedulePersistCache()
  }

  // MARK: - Persistence & Message Helpers

  private func loadCache() {
    guard let data = try? Data(contentsOf: cacheURL),
          let decoded = try? JSONDecoder().decode([ConversationSnapshot].self, from: data) else {
      return
    }
    conversations = decoded.sorted { $0.updatedAt > $1.updatedAt }
  }

  private func schedulePersistCache() {
    persistCacheTask?.cancel()
    let snapshot = conversations
    let targetURL = cacheURL
    persistCacheTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 250_000_000)
      guard !Task.isCancelled else { return }
      if let data = try? JSONEncoder().encode(snapshot) {
        try? data.write(to: targetURL, options: [.atomic])
      }
    }
  }

  private func loadGateways() {
    if let data = defaults.data(forKey: gatewaysKey),
       let decoded = try? JSONDecoder().decode([GatewayConfig].self, from: data) {
      gateways = decoded
    }
    if let raw = defaults.string(forKey: activeGatewayKey) {
      activeGatewayID = UUID(uuidString: raw)
    }
  }

  private func persistGatewaysCache() {
    if let data = try? JSONEncoder().encode(gateways) {
      defaults.set(data, forKey: gatewaysKey)
    }
    defaults.set(activeGatewayID?.uuidString, forKey: activeGatewayKey)
  }

  private func append(_ message: ChatMessage, to conversationID: UUID) {
    if let idx = conversations.firstIndex(where: { $0.id == conversationID }) {
      conversations[idx].messages.append(message)
      conversations[idx].updatedAt = max(conversations[idx].updatedAt, message.updatedAt)
    } else {
      let titleText = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
      let title = titleText.isEmpty ? "Новый чат" : String(titleText.prefix(40))
      conversations.insert(
        ConversationSnapshot(
          id: conversationID,
          title: title,
          updatedAt: message.updatedAt,
          messages: [message]
        ),
        at: 0
      )
    }
    conversations.sort { $0.updatedAt > $1.updatedAt }
  }

  private func mutateMessage(
    id messageID: UUID,
    in conversationID: UUID,
    _ mutate: (inout ChatMessage) -> Void
  ) {
    guard let cIdx = conversations.firstIndex(where: { $0.id == conversationID }),
          let mIdx = conversations[cIdx].messages.firstIndex(where: { $0.id == messageID }) else {
      return
    }
    mutate(&conversations[cIdx].messages[mIdx])
    conversations[cIdx].updatedAt = max(
      conversations[cIdx].updatedAt,
      conversations[cIdx].messages[mIdx].updatedAt
    )
  }
}

@MainActor
private final class WatchBackgroundActivity {
  private var semaphore: DispatchSemaphore?

  func begin() {
    end()
    let sem = DispatchSemaphore(value: 0)
    semaphore = sem
    ProcessInfo.processInfo.performExpiringActivity(withReason: "VektorWatchStream") { expired in
      if expired {
        sem.signal()
      } else {
        sem.wait()
      }
    }
  }

  func end() {
    semaphore?.signal()
    semaphore = nil
  }
}