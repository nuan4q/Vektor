import Foundation
import PDFKit
import SwiftData
import UIKit
import UserNotifications
import VektorCore

/// Drives one conversation: transcript, streaming, retries, attachments, documents, web search, transcription.
@MainActor
final class ChatViewModel: ObservableObject {
  @Published private(set) var messages: [ChatMessage] = []
  @Published var draft: String = ""
  @Published private(set) var isStreaming: Bool = false
  @Published private(set) var isSearchingWeb: Bool = false
  @Published private(set) var isTranscribing: Bool = false
  @Published private(set) var attachments: [ChatAttachment] = []
  @Published private(set) var fileAttachments: [ChatFileAttachment] = []
  @Published private(set) var contextTokens: Int = 0
  @Published private(set) var contextLimit: Int = 64_000
  @Published private(set) var contextWasTrimmed: Bool = false
  @Published private(set) var conversationTitle: String = "Новый чат"
  @Published private(set) var completionTick: Int = 0
  @Published private(set) var followUpSuggestions: [String] = []
  @Published var banner: String?

  @Published private(set) var conversationID: UUID
  let isIncognito: Bool
  private var hasPersistedConversation: Bool
  private var cachedConversation: ConversationRecord?

  private let repository: ChatRepository
  private let settings: SettingsStore
  private let sync: PhoneSyncService
  private let synthesizer: AnswerSpeechSynthesizer

  private struct ClientCacheKey: Equatable {
    let gatewayID: UUID
    let pinningEnabled: Bool
    let hashes: [String]
  }

  private var cachedChatClient: (key: ClientCacheKey, client: ChatCompletionClient)?
  private var cachedTranscriptionClient: (key: ClientCacheKey, client: TranscriptionClient)?
  private var streamTask: Task<Void, Never>?
  private var followUpTask: Task<Void, Never>?
  private var activeStreamToken: UUID?
  private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

  init(
    conversationID: UUID?,
    repository: ChatRepository,
    settings: SettingsStore,
    sync: PhoneSyncService,
    synthesizer: AnswerSpeechSynthesizer,
    isIncognito: Bool = false,
    initialDraft: String = ""
  ) {
    self.isIncognito = isIncognito
    if let existingID = conversationID, !isIncognito {
      self.conversationID = existingID
      self.hasPersistedConversation = true
    } else {
      self.conversationID = UUID()
      self.hasPersistedConversation = false
    }
    self.repository = repository
    self.settings = settings
    self.sync = sync
    self.synthesizer = synthesizer
    self.draft = initialDraft
    if isIncognito {
      self.conversationTitle = "Временный чат"
    }
  }

  deinit {
    streamTask?.cancel()
    followUpTask?.cancel()
  }

  var activeGateway: GatewayConfig? { settings.activeGateway }

  var canSend: Bool {
    !isStreaming && (
      !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !attachments.isEmpty
      || !fileAttachments.isEmpty
    )
  }

  /// Compact "1.8k / 64k" or "1.8k / ∞" label shown in the composer.
  var contextUsageText: String {
    let used: String
    if contextTokens >= 1_000_000 {
      used = String(format: "%.1fM", Double(contextTokens) / 1_000_000)
    } else if contextTokens >= 1_000 {
      used = String(format: "%.1fk", Double(contextTokens) / 1_000)
    } else {
      used = "\(contextTokens)"
    }
    if contextLimit == 0 {
      return "\(used) / ∞"
    }
    let limit: String
    if contextLimit >= 1_000_000 {
      limit = String(format: "%.0fM", Double(contextLimit) / 1_000_000)
    } else if contextLimit >= 1_000 {
      limit = String(format: "%.0fk", Double(contextLimit) / 1_000)
    } else {
      limit = "\(contextLimit)"
    }
    return "\(used) / \(limit)"
  }

  var contextRatio: Double {
    guard contextLimit > 0 else { return 0 }
    return min(1.0, Double(contextTokens) / Double(contextLimit))
  }

  // MARK: - Pinning-aware clients

  private func pinningConfiguration(for gateway: GatewayConfig) -> PinningConfiguration? {
    guard gateway.requiresCertificatePinning else { return nil }
    let raw = gateway.pinnedCertificateHashes.joined(separator: "\n")
    let config = PinningConfiguration.fromUserInput(raw)
    return config.isEnabled ? config : nil
  }

  private func chatClient(for gateway: GatewayConfig) -> ChatCompletionClient {
    let key = ClientCacheKey(
      gatewayID: gateway.id,
      pinningEnabled: gateway.requiresCertificatePinning,
      hashes: gateway.pinnedCertificateHashes
    )
    if let cached = cachedChatClient, cached.key == key {
      return cached.client
    }
    cachedChatClient?.client.invalidate()
    let client = ChatCompletionClient(pinning: pinningConfiguration(for: gateway))
    cachedChatClient = (key, client)
    return client
  }

  private func transcriptionClient(for gateway: GatewayConfig) -> TranscriptionClient {
    let key = ClientCacheKey(
      gatewayID: gateway.id,
      pinningEnabled: gateway.requiresCertificatePinning,
      hashes: gateway.pinnedCertificateHashes
    )
    if let cached = cachedTranscriptionClient, cached.key == key {
      return cached.client
    }
    let client = TranscriptionClient(pinning: pinningConfiguration(for: gateway))
    cachedTranscriptionClient = (key, client)
    return client
  }

  // MARK: - Loading & Sync Merge

  func load() {
    guard hasPersistedConversation else {
      updateContextUsage()
      return
    }
    if cachedConversation == nil {
      cachedConversation = repository.conversation(id: conversationID)
    }
    guard let conversation = cachedConversation else { return }
    conversationTitle = conversation.title
    messages = repository.messages(in: conversation)
    updateContextUsage()
  }

  /// Merges a single message arriving from the watch without wiping an active stream.
  func mergeIncomingMessage(_ message: ChatMessage) {
    if let index = messages.firstIndex(where: { $0.id == message.id }) {
      // Never overwrite an actively streaming message in memory.
      if isStreaming && messages[index].status == .streaming { return }
      if ChatMessage.shouldReplace(existing: messages[index], with: message) {
        messages[index] = message
      }
    } else {
      messages.append(message)
      messages.sort { $0.createdAt < $1.createdAt }
    }
    if let conv = repository.conversation(id: conversationID) {
      cachedConversation = conv
      conversationTitle = conv.title
    }
    updateContextUsage()
  }

  /// Reloads after a watch snapshot only if not currently streaming; otherwise merges safely.
  func reloadFromSync() {
    guard !isStreaming else {
      guard let conv = repository.conversation(id: conversationID) else { return }
      for msg in repository.messages(in: conv) {
        mergeIncomingMessage(msg)
      }
      return
    }
    load()
  }

  var conversation: ConversationRecord? {
    if let cachedConversation { return cachedConversation }
    guard hasPersistedConversation else { return nil }
    let fetched = repository.conversation(id: conversationID)
    cachedConversation = fetched
    return fetched
  }

  private func ensurePersistedConversation(firstUserText: String) -> ConversationRecord {
    if let existing = conversation {
      return existing
    }
    let title = ConversationRecord.derivedTitle(from: firstUserText)
    let created = repository.createConversation(id: conversationID, title: title)
    cachedConversation = created
    hasPersistedConversation = true
    conversationTitle = created.title
    return created
  }

  // MARK: - Composer

  func attach(imageData: Data) {
    do {
      let prepared = try ImagePreprocessor.prepareJPEG(from: imageData)
      attachments.append(ImagePreprocessor.attachment(from: prepared))
    } catch {
      banner = error.localizedDescription
    }
  }

  func removeAttachment(_ id: UUID) {
    attachments.removeAll { $0.id == id }
  }

  func attachSolvePhoto(imageData: Data) {
    attach(imageData: imageData)
    draft = "Реши все эти задачи."
    send()
  }

  func attachDocument(url: URL) {
    let filename = url.lastPathComponent
    let ext = url.pathExtension.lowercased()
    var extracted = ""
    var byteCount = 0

    if ext == "pdf" {
      if let pdf = PDFDocument(url: url) {
        extracted = pdf.string ?? ""
        byteCount = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? extracted.utf8.count
      }
    } else if let data = try? Data(contentsOf: url) {
      byteCount = data.count
      extracted = String(data: data, encoding: .utf8)
        ?? String(data: data, encoding: .utf16)
        ?? ""
    }

    let trimmed = extracted.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      banner = "Не удалось извлечь текст из файла «\(filename)»."
      return
    }
    let capped = String(trimmed.prefix(24_000))
    fileAttachments.append(
      ChatFileAttachment(filename: filename, extractedText: capped, byteCount: byteCount)
    )
  }

  func removeFileAttachment(_ id: UUID) {
    fileAttachments.removeAll { $0.id == id }
  }

  func transcribe(_ recording: AudioRecorder.Recording) async {
    guard let gateway = settings.activeGateway else {
      banner = "Сначала добавьте шлюз в Настройках."
      return
    }
    guard let token = settings.token(for: gateway) else {
      banner = ChatStreamError.missingToken.localizedDescription
      return
    }

    isTranscribing = true
    defer {
      isTranscribing = false
      try? FileManager.default.removeItem(at: recording.url)
    }

    do {
      let client = transcriptionClient(for: gateway)
      let text = try await client.transcribe(audioURL: recording.url, gateway: gateway, token: token)
      draft = draft.isEmpty ? text : draft + " " + text
    } catch {
      banner = error.localizedDescription
    }
  }

  // MARK: - Sending

  func sendFollowUp(_ suggestion: String) {
    guard !isStreaming else { return }
    let trimmed = suggestion.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    draft = trimmed
    send()
  }

  func branch(upTo messageID: UUID) -> UUID? {
    guard !isIncognito, let conv = conversation else { return nil }
    let forked = repository.forkConversation(from: conv, upTo: messageID)
    sync.shareSummaries(repository.summaries())
    return forked.id
  }

  func send() {
    guard canSend else { return }
    guard let gateway = settings.activeGateway, gateway.isUsable else {
      banner = "Настройте URL шлюза и модель в Настройках."
      return
    }

    followUpTask?.cancel()
    followUpSuggestions = []

    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let isFirstMessage = messages.isEmpty
    let titleSeed = text.isEmpty ? (fileAttachments.first?.filename ?? "Фото") : text

    let outgoing = ChatMessage(
      role: .user,
      text: text,
      attachments: attachments,
      fileAttachments: fileAttachments
    )

    if !isIncognito {
      let conversation = ensurePersistedConversation(firstUserText: titleSeed)
      repository.append(outgoing, to: conversation)
      conversationTitle = conversation.title
      sync.shareMessage(outgoing, conversationID: conversationID)
      if isFirstMessage {
        sync.shareSummaries(repository.summaries())
      }
    }
    messages.append(outgoing)

    draft = ""
    attachments = []
    fileAttachments = []

    let placeholder = ChatMessage(
      role: .assistant,
      text: "",
      status: .streaming,
      gatewayID: gateway.id,
      model: gateway.model
    )
    if !isIncognito, let conversation = conversation {
      repository.append(placeholder, to: conversation)
    }
    messages.append(placeholder)
    updateContextUsage()

    let history = messages.filter { $0.id != placeholder.id }
    stream(
      assistantID: placeholder.id,
      gateway: gateway,
      history: history,
      shouldAutoTitle: isFirstMessage && !isIncognito
    )
  }

  func stop() {
    guard isStreaming else { return }
    // Only cancel the task; the task's cancellation branch finalizes state once.
    if let task = streamTask {
      task.cancel()
    } else if let id = messages.last(where: { $0.role == .assistant && $0.status == .streaming })?.id {
      stopStreaming(assistantID: id)
    }
  }

  func editAndRegenerate(messageID: UUID, newText: String) {
    guard !isStreaming else { return }
    let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let index = messages.firstIndex(where: { $0.id == messageID }),
          messages[index].role == .user else { return }
    guard let gateway = settings.activeGateway, gateway.isUsable else {
      banner = "Настройте URL шлюза и модель в Настройках."
      return
    }

    followUpTask?.cancel()
    followUpSuggestions = []

    var edited = messages[index]
    edited.text = trimmed
    edited.bumpVersion()
    messages[index] = edited
    messages = Array(messages[...index])
    if !isIncognito, let conversation = conversation {
      repository.update(edited)
      repository.truncateAfter(messageID, in: conversation)
      sync.shareMessage(edited, conversationID: conversationID)
    }

    let placeholder = ChatMessage(
      role: .assistant,
      text: "",
      status: .streaming,
      gatewayID: gateway.id,
      model: gateway.model
    )
    if !isIncognito, let conversation = conversation {
      repository.append(placeholder, to: conversation)
    }
    messages.append(placeholder)
    updateContextUsage()

    let history = messages.filter { $0.id != placeholder.id }
    stream(assistantID: placeholder.id, gateway: gateway, history: history, shouldAutoTitle: false)
  }

  func retry(_ messageID: UUID) {
    guard !isStreaming else { return }
    guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
    guard let gateway = settings.activeGateway, gateway.isUsable else {
      banner = "Настройте URL шлюза и модель в Настройках."
      return
    }
    followUpTask?.cancel()
    followUpSuggestions = []
    var message = messages[index]
    message.text = ""
    message.reasoning = nil
    message.reasoningDuration = nil
    message.status = .streaming
    message.failureMessage = nil
    message.gatewayID = gateway.id
    message.model = gateway.model
    message.bumpVersion()
    messages[index] = message
    persist(message)

    updateContextUsage()
    let history = Array(messages[..<index])
    stream(assistantID: messageID, gateway: gateway, history: history, shouldAutoTitle: false)
  }

  // MARK: - Streaming

  private func stream(
    assistantID: UUID,
    gateway: GatewayConfig,
    history: [ChatMessage],
    shouldAutoTitle: Bool
  ) {
    streamTask?.cancel()
    let generation = UUID()
    activeStreamToken = generation

    guard let token = settings.token(for: gateway), !token.trimmingCharacters(in: .whitespaces).isEmpty else {
      failStreaming(assistantID: assistantID, error: ChatStreamError.missingToken)
      return
    }

    var effectiveGateway = gateway
    effectiveGateway.systemPrompt = settings.effectiveSystemPrompt(for: gateway)

    let fitted = ChatContextBuilder.fit(
      history,
      limit: settings.contextTokenLimit,
      reserveForAnswer: effectiveGateway.maxTokens
    )
    contextLimit = settings.contextTokenLimit
    contextTokens = TokenEstimator.estimate(effectiveGateway.systemPrompt) + fitted.estimatedTokens
    contextWasTrimmed = fitted.wasTrimmed

    isStreaming = true
    banner = nil
    beginStreamBackgroundTask()

    let client = chatClient(for: effectiveGateway)
    let wantsWebSearch = settings.webSearchEnabled
    let tavilyKey = settings.tavilyAPIKey()

    streamTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.activeStreamToken == generation {
          self.endStreamBackgroundTask()
        }
      }
      var attempt = 0
      var useTools = wantsWebSearch && !(tavilyKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      var didRunToolRound = false
      var extraWireMessages: [ChatCompletionRequest.Message] = []

      while true {
        let attemptThrottler = StreamDeltaThrottler(interval: 0.08)
        let reasoningThrottler = StreamDeltaThrottler(interval: 0.12)
        var thinkSplitter = ThinkTagSplitter()
        var reasoningStart: Date?
        var reasoningDuration: Double?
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
          var usage: TokenUsage?
          for try await chunk in stream {
            if Task.isCancelled { break }
            if let reported = chunk.usage { usage = reported }
            if !chunk.toolCallDeltas.isEmpty {
              toolAccumulator.append(chunk.toolCallDeltas)
            }

            var incomingReasoning = chunk.reasoningDelta
            var incomingContent = ""
            if !chunk.delta.isEmpty {
              let split = thinkSplitter.push(chunk.delta)
              if !split.reasoning.isEmpty {
                incomingReasoning += split.reasoning
              }
              incomingContent = split.content
            }

            if !incomingReasoning.isEmpty {
              receivedText = true
              if reasoningStart == nil { reasoningStart = Date() }
              if let rText = reasoningThrottler.append(incomingReasoning) {
                if self.activeStreamToken == generation {
                  self.applyStreamingReasoning(rText, duration: nil, to: assistantID)
                }
              }
            }

            if !incomingContent.isEmpty {
              receivedText = true
              if let start = reasoningStart, reasoningDuration == nil {
                reasoningDuration = Date().timeIntervalSince(start)
                let flushedReasoning = reasoningThrottler.flush()
                if !flushedReasoning.isEmpty, self.activeStreamToken == generation {
                  self.applyStreamingReasoning(flushedReasoning, duration: reasoningDuration, to: assistantID)
                }
              }
              if let text = attemptThrottler.append(incomingContent) {
                if self.activeStreamToken == generation {
                  self.applyStreamingText(text, to: assistantID)
                }
              }
            }
            if chunk.isFinal { break }
          }
          guard self.activeStreamToken == generation else { return }

          // Flush any trailing partial `<think>` buffer.
          let tail = thinkSplitter.flush()
          if !tail.reasoning.isEmpty {
            if reasoningStart == nil { reasoningStart = Date() }
            _ = reasoningThrottler.append(tail.reasoning)
          }
          if !tail.content.isEmpty {
            _ = attemptThrottler.append(tail.content)
          }
          let finalReasoning = reasoningThrottler.flush()
          if !finalReasoning.isEmpty {
            if let start = reasoningStart, reasoningDuration == nil {
              reasoningDuration = Date().timeIntervalSince(start)
            }
            self.applyStreamingReasoning(finalReasoning, duration: reasoningDuration, to: assistantID)
          }

          // If the model decided to call `web_search`, run Tavily and stream the grounded answer.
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
                  let searchResult = try await TavilySearchClient().search(query: query, apiKey: tavilyKey, maxResults: 5)
                  allSources.append(contentsOf: searchResult.sources)
                  let content = searchResult.sources.isEmpty
                    ? "Поиск не вернул результатов."
                    : searchResult.formattedContext()
                  toolResultMessages.append(.init(role: "tool", content: .text(content), toolCallID: call.id))
                } catch {
                  let errText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                  toolResultMessages.append(.init(role: "tool", content: .text("Ошибка поиска: \(errText)"), toolCallID: call.id))
                }
              }

              self.isSearchingWeb = false
              guard self.activeStreamToken == generation, !Task.isCancelled else { return }
              if !allSources.isEmpty {
                self.applySources(allSources, to: assistantID)
              }
              extraWireMessages = [
                .init(role: "assistant", content: nil, toolCalls: assistantToolPayloads)
              ] + toolResultMessages
              didRunToolRound = true
              useTools = false
              continue
            }
          }

          if Task.isCancelled {
            let partial = attemptThrottler.flush()
            if !partial.isEmpty {
              self.applyStreamingText(partial, to: assistantID)
            }
            self.stopStreaming(assistantID: assistantID)
          } else {
            let finalText = attemptThrottler.flush()
            let isEmptyAnswer = finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if attempt == 0, !receivedText, isEmptyAnswer {
              attempt = 1
              try? await Task.sleep(nanoseconds: 600_000_000)
              if Task.isCancelled || self.activeStreamToken != generation {
                if self.activeStreamToken == generation {
                  self.stopStreaming(assistantID: assistantID)
                }
                return
              }
              continue
            }
            self.completeStreaming(
              assistantID: assistantID,
              text: finalText,
              usage: usage,
              gateway: gateway,
              token: token,
              shouldAutoTitle: shouldAutoTitle
            )
          }
          break
        } catch {
          self.isSearchingWeb = false
          guard self.activeStreamToken == generation else { return }

          if Task.isCancelled || error is CancellationError {
            let partial = attemptThrottler.flush()
            if !partial.isEmpty {
              self.applyStreamingText(partial, to: assistantID)
            }
            self.stopStreaming(assistantID: assistantID)
            break
          }

          // Fallback for gateways/models that reject the `tools` parameter with HTTP 400/422.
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
                self.stopStreaming(assistantID: assistantID)
              }
              return
            }
            continue
          }

          self.failStreaming(assistantID: assistantID, error: error)
          break
        }
      }
      if self.activeStreamToken == generation {
        self.streamTask = nil
      }
    }
  }

  private func applyStreamingText(_ text: String, to assistantID: UUID) {
    guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
    messages[index].text = text
    messages[index].status = .streaming
  }

  private func applyStreamingReasoning(_ reasoning: String, duration: Double?, to assistantID: UUID) {
    guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
    messages[index].reasoning = reasoning
    if let duration {
      messages[index].reasoningDuration = duration
    }
    messages[index].status = .streaming
  }

  private func applySources(_ sources: [SearchSource], to assistantID: UUID) {
    guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return }
    messages[index].sources = sources
  }

  private func completeStreaming(
    assistantID: UUID,
    text: String,
    usage: TokenUsage?,
    gateway: GatewayConfig,
    token: String,
    shouldAutoTitle: Bool
  ) {
    guard let index = messages.firstIndex(where: { $0.id == assistantID }) else {
      isStreaming = false
      return
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    messages[index].text = text
    messages[index].usage = usage
    messages[index].status = trimmed.isEmpty ? .failed : .complete
    if trimmed.isEmpty {
      messages[index].failureMessage = ChatStreamError.emptyAnswer.localizedDescription
    }
    messages[index].bumpVersion()
    isStreaming = false
    persist(messages[index])
    share(messages[index])
    updateContextUsage()

    if !trimmed.isEmpty {
      completionTick += 1
      notifyReplyReadyIfBackgrounded(replyText: trimmed)
      if settings.speakAnswersAloud {
        speak(messages[index])
      }
      if shouldAutoTitle && settings.autoTitleChats && !isIncognito {
        let userText = messages.first(where: { $0.role == .user })?.text ?? ""
        requestAutoTitle(userText: userText, assistantText: text, gateway: gateway, token: token)
      }
      if settings.followUpSuggestionsEnabled {
        let lastUser = messages.last(where: { $0.role == .user })?.text ?? ""
        requestFollowUpSuggestions(userText: lastUser, assistantText: text, gateway: gateway, token: token)
      }
    }
  }

  private func requestFollowUpSuggestions(
    userText: String,
    assistantText: String,
    gateway: GatewayConfig,
    token: String
  ) {
    followUpTask?.cancel()
    var sugGateway = gateway
    sugGateway.systemPrompt = "Верни ровно JSON-массив из 3 очень коротких продолжений диалога (до 6 слов каждое, на языке ответа), без пояснений и без markdown. Пример: [\"Приведи пример\", \"Объясни проще\", \"Какие есть альтернативы?\"]"
    sugGateway.maxTokens = 120
    sugGateway.temperature = 0.5

    let prompt = "Вопрос: \(String(userText.prefix(240)))\nОтвет: \(String(assistantText.prefix(400)))"
    let quickClient = ChatCompletionClient(
      pinning: pinningConfiguration(for: gateway),
      timeouts: .init(firstByte: 15, resource: 25)
    )
    followUpTask = Task { @MainActor [weak self] in
      defer { quickClient.invalidate() }
      guard let self else { return }
      do {
        let raw = try await quickClient.sendOnce(
          gateway: sugGateway,
          token: token,
          messages: [ChatMessage(role: .user, text: prompt)]
        )
        guard !Task.isCancelled else { return }
        let parsed = Self.parseFollowUpJSON(raw)
        if !parsed.isEmpty {
          self.followUpSuggestions = Array(parsed.prefix(3))
        }
      } catch {
        // Non-critical UI enhancement — ignore silently.
      }
    }
  }

  private static func parseFollowUpJSON(_ raw: String) -> [String] {
    var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let start = cleaned.firstIndex(of: "["), let end = cleaned.lastIndex(of: "]"), start < end {
      cleaned = String(cleaned[start...end])
    }
    guard let data = cleaned.data(using: .utf8),
          let list = try? JSONDecoder().decode([String].self, from: data) else {
      return []
    }
    return list
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && $0.count <= 64 }
  }

  private func requestAutoTitle(
    userText: String,
    assistantText: String,
    gateway: GatewayConfig,
    token: String
  ) {
    guard !userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    var titleGateway = gateway
    titleGateway.systemPrompt = "Придумай очень короткое название для этого диалога (3–5 слов, без кавычек и точки в конце)."
    titleGateway.maxTokens = 16
    titleGateway.temperature = 0.3

    let prompt = "Вопрос: \(String(userText.prefix(200)))\nОтвет: \(String(assistantText.prefix(200)))"
    let quickClient = ChatCompletionClient(
      pinning: pinningConfiguration(for: gateway),
      timeouts: .init(firstByte: 15, resource: 30)
    )
    Task { @MainActor [weak self] in
      defer { quickClient.invalidate() }
      guard let self else { return }
      do {
        let raw = try await quickClient.sendOnce(
          gateway: titleGateway,
          token: token,
          messages: [ChatMessage(role: .user, text: prompt)]
        )
        let cleaned = raw
          .trimmingCharacters(in: .whitespacesAndNewlines)
          .trimmingCharacters(in: CharacterSet(charactersIn: "\"«»'."))
        guard !cleaned.isEmpty, let conv = self.conversation else { return }
        let finalTitle = String(cleaned.prefix(48))
        self.repository.rename(conv, title: finalTitle)
        self.conversationTitle = finalTitle
        self.sync.shareSummaries(self.repository.summaries())
      } catch {
        // Fallback title from first 40 chars is already set on conversation.
      }
    }
  }

  private func stopStreaming(assistantID: UUID) {
    guard let index = messages.firstIndex(where: { $0.id == assistantID }) else {
      isStreaming = false
      return
    }
    messages[index].status = .stopped
    messages[index].bumpVersion()
    isStreaming = false
    persist(messages[index])
    share(messages[index])
    updateContextUsage()
  }

  private func failStreaming(assistantID: UUID, error: Error) {
    guard let index = messages.firstIndex(where: { $0.id == assistantID }) else {
      isStreaming = false
      return
    }
    let description: String
    if let urlError = error as? URLError, urlError.code == .timedOut {
      description = "Шлюз не ответил вовремя. Модель может ещё работать — нажмите «Повторить»."
    } else {
      description = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
    messages[index].status = .failed
    messages[index].failureMessage = description
    messages[index].bumpVersion()
    isStreaming = false
    persist(messages[index])
    share(messages[index])
    updateContextUsage()
  }

  func refreshContextUsage() {
    updateContextUsage()
  }

  private func updateContextUsage() {
    let gateway = activeGateway
    contextLimit = settings.contextTokenLimit
    let fitted = ChatContextBuilder.fit(
      messages,
      limit: contextLimit,
      reserveForAnswer: gateway?.maxTokens ?? 2_048
    )
    contextTokens = TokenEstimator.estimate(gateway?.systemPrompt ?? "") + fitted.estimatedTokens
    contextWasTrimmed = fitted.wasTrimmed
  }

  private func persist(_ message: ChatMessage) {
    guard !isIncognito else { return }
    // repository.update already updates conversation.updatedAt and saves once.
    repository.update(message)
  }

  private func share(_ message: ChatMessage) {
    guard !isIncognito else { return }
    sync.shareMessage(message, conversationID: conversationID)
  }

  func speak(_ message: ChatMessage) {
    synthesizer.speak(
      message.text,
      language: settings.dictationLocale,
      voiceIdentifier: settings.speechVoiceIdentifier.isEmpty ? nil : settings.speechVoiceIdentifier,
      rate: settings.speechRate
    )
  }

  func stopSpeaking() {
    synthesizer.stop()
  }

  // MARK: - Background Survival & Notification

  private func beginStreamBackgroundTask() {
    endStreamBackgroundTask()
    backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "VektorChatStream") { [weak self] in
      Task { @MainActor [weak self] in
        self?.endStreamBackgroundTask()
      }
    }
  }

  private func endStreamBackgroundTask() {
    guard backgroundTaskID != .invalid else { return }
    let taskID = backgroundTaskID
    backgroundTaskID = .invalid
    UIApplication.shared.endBackgroundTask(taskID)
  }

  private func notifyReplyReadyIfBackgrounded(replyText: String) {
    guard UIApplication.shared.applicationState != .active else { return }
    let title = isIncognito ? "Vektor ответил" : conversationTitle
    let preview: String
    if isIncognito {
      preview = "Ответ готов во временном чате."
    } else {
      let plain = SpeechTextFormatter.plainText(from: replyText)
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      preview = String((plain.isEmpty ? replyText : plain).prefix(140))
    }

    Task {
      let center = UNUserNotificationCenter.current()
      let settings = await center.notificationSettings()
      guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = preview
      content.sound = .default
      let request = UNNotificationRequest(
        identifier: "vektor-reply-\(UUID().uuidString)",
        content: content,
        trigger: nil
      )
      try? await center.add(request)
    }
  }

  func exportMarkdown() -> String {
    if let conv = conversation {
      return repository.exportMarkdown(of: conv)
    }
    return messages
      .filter { $0.role != .system }
      .map { "**\($0.role == .user ? "Вы" : "Vektor"):**\n\($0.text)" }
      .joined(separator: "\n\n---\n\n")
  }
}
