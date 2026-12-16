import Combine
import Foundation
import SwiftData
import VektorCore

/// The app's object graph and phone ↔ watch coordination.
///
/// Created with a valid `ModelContext` from launch so early WatchConnectivity events are
/// never dropped.
@MainActor
final class AppModel: ObservableObject {
  struct IncomingMessageEvent: Equatable {
    let id = UUID()
    let conversationID: UUID
    let message: ChatMessage
  }

  let settings: SettingsStore
  let sync: PhoneSyncService
  let synthesizer: AnswerSpeechSynthesizer
  let modelContext: ModelContext
  let storageUnavailable: Bool

  @Published private(set) var watchReachable = false
  @Published private(set) var watchActivated = false
  @Published private(set) var lastWatchEvent: String = "—"
  /// Set when the watch writes a single message, so an open chat merges without wiping streaming text.
  @Published private(set) var incomingMessageEvent: IncomingMessageEvent?
  /// Set when the watch writes a full conversation snapshot.
  @Published private(set) var syncedConversationID: UUID?

  private var cancellables: Set<AnyCancellable> = []
  private var syncLoopTask: Task<Void, Never>?
  private var lastSentContextSignature: String = ""

  init(modelContext: ModelContext, storageUnavailable: Bool = false) {
    self.modelContext = modelContext
    self.storageUnavailable = storageUnavailable
    self.settings = SettingsStore()
    self.sync = PhoneSyncService()
    self.synthesizer = AnswerSpeechSynthesizer()

    // Recover any streams left in `.streaming` from a previous termination.
    let repo = ChatRepository(context: modelContext)
    repo.recoverInterruptedStreams()
    if settings.autoDeleteDays > 0 {
      let deleted = repo.deleteConversationsOlderThan(days: settings.autoDeleteDays)
      for id in deleted {
        sync.shareDeletedConversation(id)
      }
    }

    syncLoopTask = Task { @MainActor [weak self] in
      guard let self else { return }
      for await event in self.sync.events {
        self.handle(event)
      }
    }
    sync.activate()

    observeSettings()
    publishSettingsToWatch(force: true)
  }

  deinit {
    syncLoopTask?.cancel()
  }

  private func observeSettings() {
    settings.$gateways
      .dropFirst()
      .sink { [weak self] _ in self?.publishSettingsToWatch(force: false) }
      .store(in: &cancellables)

    settings.$activeGatewayID
      .dropFirst()
      .sink { [weak self] _ in self?.publishSettingsToWatch(force: false) }
      .store(in: &cancellables)

    settings.$watchAccessEnabled
      .dropFirst()
      .sink { [weak self] enabled in
        guard let self else { return }
        if enabled {
          self.publishSettingsToWatch(force: true)
        } else {
          self.sync.revokeToken(gatewayID: nil)
          self.publishSettingsToWatch(force: true)
        }
      }
      .store(in: &cancellables)

    settings.$watchPreferencesUpdatedAt
      .dropFirst()
      .sink { [weak self] _ in
        guard let self else { return }
        self.sync.shareWatchPreferences(self.settings.watchPreferences)
      }
      .store(in: &cancellables)

    settings.$presets
      .dropFirst()
      .sink { [weak self] _ in
        self?.publishSettingsToWatch(force: true)
      }
      .store(in: &cancellables)
  }

  // MARK: - Gateway mutations with watch sync

  func removeGateway(_ gateway: GatewayConfig) {
    settings.remove(gateway)
    sync.revokeToken(gatewayID: gateway.id)
    publishSettingsToWatch(force: true)
  }

  func revokeAllWatchTokens() {
    settings.watchAccessEnabled = false
    sync.revokeToken(gatewayID: nil)
    publishSettingsToWatch(force: true)
  }

  // MARK: - Watch events

  private func handle(_ event: PhoneSyncService.Event) {
    switch event {
    case .activated(let supported):
      watchActivated = supported
      if supported {
        publishSettingsToWatch(force: true)
      }
    case .reachability(let reachable):
      watchReachable = reachable
      if reachable {
        // Only push index and changed context; never re-send unchanged tokens on reachability flaps.
        shareIndex()
        publishSettingsToWatch(force: false)
      }
    case .received(let envelope):
      lastWatchEvent = envelope.kindIdentifier
      switch envelope {
      case .requestRefresh:
        publishSettingsToWatch(force: true)
      case .adoptedActiveGateway(let id):
        settings.setActive(id)
        publishSettingsToWatch(force: false)
      case .adoptedModel(let gatewayID, let model):
        settings.setModel(model, gatewayID: gatewayID)
        publishSettingsToWatch(force: false)
      case .requestConversation(let identifier):
        let repository = ChatRepository(context: modelContext)
        guard let record = repository.conversation(id: identifier) else { break }
        sync.shareSnapshot(repository.snapshot(of: record))
      case .deletedConversation(let identifier):
        ChatRepository(context: modelContext).deleteConversation(id: identifier)
      case .deletedAllConversations:
        ChatRepository(context: modelContext).deleteAllConversations()
      case .message(let conversationID, let message):
        ChatRepository(context: modelContext).apply(message: message, conversationID: conversationID)
        incomingMessageEvent = IncomingMessageEvent(conversationID: conversationID, message: message)
      case .snapshot(let snapshot):
        ChatRepository(context: modelContext).apply(snapshot: snapshot)
        syncedConversationID = snapshot.id
      case .watchPreferences(let prefs):
        settings.applyWatchPreferences(prefs)
      case .speechRelayRequest(let requestID, let audio, let locale):
        handleSpeechRelayRequest(requestID: requestID, audio: audio, locale: locale)
      default:
        break
      }
    }
  }

  private func handleSpeechRelayRequest(requestID: UUID, audio: Data, locale: String) {
    let tempURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("vektor-relay-\(requestID.uuidString).m4a")
    Task { @MainActor [weak self] in
      defer { try? FileManager.default.removeItem(at: tempURL) }
      guard let self else { return }
      do {
        try audio.write(to: tempURL, options: .atomic)
        let effectiveLocale = locale.isEmpty ? self.settings.dictationLocale : locale
        let text = try await LiveDictation.transcribeAudioFile(url: tempURL, localeIdentifier: effectiveLocale)
        self.sync.shareSpeechRelayReply(requestID: requestID, text: text, errorMessage: nil)
      } catch {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        self.sync.shareSpeechRelayReply(requestID: requestID, text: nil, errorMessage: message)
      }
    }
  }

  /// Pushes settings, the active selection, watch preferences, and — only when watch access
  /// is enabled — tokens for watch-eligible gateways. Skips redundant pushes unless `force`.
  func publishSettingsToWatch(force: Bool = false) {
    let (allowedGateways, activeID) = settings.gatewaySnapshot()
    var tokens: [UUID: String] = [:]
    if settings.watchAccessEnabled {
      for gw in allowedGateways {
        if let token = settings.token(for: gw), !token.isEmpty {
          tokens[gw.id] = token
        }
      }
    }
    let prefs = settings.watchPreferences
    let presets = settings.presets
    let tavilyKey = settings.watchAccessEnabled ? settings.tavilyAPIKey() : nil

    let signature = "\(allowedGateways.map { "\($0.id):\($0.model):\($0.name)" }.joined(separator: ","))|\(activeID?.uuidString ?? "")|\(tokens.keys.map(\.uuidString).sorted().joined(separator: ","))|\(settings.watchAccessEnabled)|\(prefs.updatedAt.timeIntervalSince1970)|\(presets.count)|\(tavilyKey != nil)"
    if force || signature != lastSentContextSignature {
      lastSentContextSignature = signature
      sync.shareContext(
        gateways: allowedGateways,
        active: activeID,
        tokens: tokens,
        preferences: prefs,
        presets: presets,
        tavilyKey: tavilyKey
      )
      settings.lastSyncDescription = "Синхр. \(Date().formatted(date: .omitted, time: .shortened))"
    }

    shareIndex()
  }

  func shareIndex() {
    sync.shareSummaries(ChatRepository(context: modelContext).summaries())
  }

  func shareConversation(_ snapshot: ConversationSnapshot) {
    sync.shareSnapshot(snapshot)
  }

  func shareIndex(_ summaries: [ConversationSummary]) {
    sync.shareSummaries(summaries)
  }

  func shareMessage(_ message: ChatMessage, conversationID: UUID) {
    sync.shareMessage(message, conversationID: conversationID)
  }

  func shareDeletedConversation(_ id: UUID) {
    sync.shareDeletedConversation(id)
  }

  func shareDeletedAllConversations() {
    sync.shareDeletedAllConversations()
  }
}
