import Foundation
import VektorCore
import WatchConnectivity

/// iPhone half of the phone ↔ watch bridge.
///
/// All mutable state is serialized on `queue`. Inbound events are delivered through a
/// single ordered `AsyncStream<Event>` so the app never applies `.token` before `.gateways`.
final class PhoneSyncService: NSObject {
  enum Event: Sendable {
    case activated(isSupported: Bool)
    case reachability(Bool)
    case received(SyncEnvelope)
  }

  let events: AsyncStream<Event>
  private let continuation: AsyncStream<Event>.Continuation

  private let queue = DispatchQueue(label: "com.vektor.phoneSync")
  private var session: WCSession?
  private var pendingSnapshots: [ConversationSnapshot] = []
  private var pendingEnvelopes: [SyncEnvelope] = []
  private var latestContext: [String: Any] = [:]
  private var inFlightSnapshotFiles: [URL] = []

  override init() {
    var captured: AsyncStream<Event>.Continuation!
    self.events = AsyncStream<Event> { continuation in
      captured = continuation
    }
    self.continuation = captured
    super.init()
  }

  var isSupported: Bool { WCSession.isSupported() }

  var isReachable: Bool {
    queue.sync {
      guard let session, session.activationState == .activated else { return false }
      return session.isReachable
    }
  }

  func activate() {
    queue.async { [weak self] in
      guard let self else { return }
      guard WCSession.isSupported() else {
        self.continuation.yield(.activated(isSupported: false))
        return
      }
      let session = WCSession.default
      session.delegate = self
      session.activate()
      self.session = session
    }
  }

  // MARK: - Outbound

  /// Updates the application context with gateways, active gateway, watch preferences,
  /// presets, optional per-gateway tokens, and optional Tavily key.
  func shareContext(
    gateways: [GatewayConfig],
    active: UUID?,
    tokens: [UUID: String],
    preferences: WatchPreferences,
    presets: [AssistantPreset],
    tavilyKey: String?
  ) {
    queue.async { [weak self] in
      guard let self else { return }
      var context: [String: Any] = [:]
      if let payload = try? JSONEncoder().encode(SyncEnvelope.gateways(gateways)) {
        context["payload"] = payload
      }
      if let active, let activeData = try? JSONEncoder().encode(SyncEnvelope.activeGateway(active)) {
        context["active"] = activeData
      }
      if let prefsData = try? JSONEncoder().encode(SyncEnvelope.watchPreferences(preferences)) {
        context["preferences"] = prefsData
      }
      if let presetsData = try? JSONEncoder().encode(SyncEnvelope.presets(presets)) {
        context["presets"] = presetsData
      }
      if let tavilyKey, !tavilyKey.isEmpty {
        context["tavilyKey"] = tavilyKey
      }
      if !tokens.isEmpty {
        var encodedTokens: [String: String] = [:]
        for (id, value) in tokens {
          encodedTokens[id.uuidString] = value
        }
        context["tokens"] = encodedTokens
      }
      self.latestContext = context

      guard let session = self.session, session.activationState == .activated else { return }
      self.pushContextLocked(context, on: session)

      if session.isReachable {
        if let active {
          self.sendOnWireLocked(.activeGateway(active), on: session, allowUserInfoFallback: true)
        }
        self.sendOnWireLocked(.presets(presets), on: session, allowUserInfoFallback: true)
        if let tavilyKey, !tavilyKey.isEmpty {
          self.sendOnWireLocked(.tavilyKey(tavilyKey), on: session, allowUserInfoFallback: false)
        } else {
          self.sendOnWireLocked(.tavilyKey(nil), on: session, allowUserInfoFallback: true)
        }
        for (id, value) in tokens {
          self.sendOnWireLocked(.token(gatewayID: id, token: value), on: session, allowUserInfoFallback: false)
        }
      }
    }
  }

  /// Revokes a single gateway token (or all tokens if `gatewayID == nil`) on the watch.
  func revokeToken(gatewayID: UUID?) {
    queue.async { [weak self] in
      guard let self else { return }
      if var tokens = self.latestContext["tokens"] as? [String: String] {
        if let gatewayID {
          tokens.removeValue(forKey: gatewayID.uuidString)
        } else {
          tokens.removeAll()
        }
        if tokens.isEmpty {
          self.latestContext.removeValue(forKey: "tokens")
        } else {
          self.latestContext["tokens"] = tokens
        }
      }
      if let session = self.session, session.activationState == .activated {
        if !self.latestContext.isEmpty {
          self.pushContextLocked(self.latestContext, on: session)
        }
        self.sendOnWireLocked(.revokeToken(gatewayID: gatewayID), on: session, allowUserInfoFallback: true)
      } else {
        self.pendingEnvelopes.append(.revokeToken(gatewayID: gatewayID))
      }
    }
  }

  func shareSummaries(_ summaries: [ConversationSummary]) {
    enqueueOrSend(.index(summaries))
  }

  func shareMessage(_ message: ChatMessage, conversationID: UUID) {
    enqueueOrSend(.message(conversationID: conversationID, message: message))
  }

  func shareDeletedConversation(_ id: UUID) {
    enqueueOrSend(.deletedConversation(id))
  }

  func shareDeletedAllConversations() {
    enqueueOrSend(.deletedAllConversations)
  }

  func shareSpeechRelayReply(requestID: UUID, text: String?, errorMessage: String?) {
    enqueueOrSend(.speechRelayReply(requestID: requestID, text: text, errorMessage: errorMessage))
  }

  func shareWatchPreferences(_ preferences: WatchPreferences) {
    queue.async { [weak self] in
      guard let self else { return }
      if let prefsData = try? JSONEncoder().encode(SyncEnvelope.watchPreferences(preferences)) {
        self.latestContext["preferences"] = prefsData
      }
      if let session = self.session, session.activationState == .activated {
        if !self.latestContext.isEmpty {
          self.pushContextLocked(self.latestContext, on: session)
        }
        self.sendOnWireLocked(.watchPreferences(preferences), on: session, allowUserInfoFallback: true)
      } else {
        self.pendingEnvelopes.append(.watchPreferences(preferences))
      }
    }
  }

  func shareSnapshot(_ snapshot: ConversationSnapshot) {
    queue.async { [weak self] in
      guard let self else { return }
      guard let session = self.session, session.activationState == .activated else {
        self.pendingSnapshots.append(snapshot)
        return
      }
      self.transferSnapshotLocked(snapshot, on: session)
    }
  }

  private func enqueueOrSend(_ envelope: SyncEnvelope) {
    queue.async { [weak self] in
      guard let self else { return }
      guard let session = self.session, session.activationState == .activated else {
        self.pendingEnvelopes.append(envelope)
        return
      }
      let allowFallback: Bool
      if case .token = envelope { allowFallback = false } else { allowFallback = true }
      self.sendOnWireLocked(envelope, on: session, allowUserInfoFallback: allowFallback)
    }
  }

  private func pushContextLocked(_ context: [String: Any], on session: WCSession) {
    do {
      try session.updateApplicationContext(context)
    } catch {
      VLog.error("applicationContext update failed: \(error.localizedDescription)")
    }
  }

  private func transferSnapshotLocked(_ snapshot: ConversationSnapshot, on session: WCSession) {
    guard let data = try? JSONEncoder().encode(SyncEnvelope.snapshot(snapshot)) else { return }
    let filename = "vektor-snapshot-\(snapshot.id.uuidString)-\(UUID().uuidString).json"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
    do {
      try data.write(to: url, options: .atomic)
      inFlightSnapshotFiles.append(url)
      session.transferFile(url, metadata: ["kind": "snapshot", "filename": filename])
    } catch {
      VLog.error("snapshot transfer preparation failed: \(error.localizedDescription)")
    }
  }

  private func sendOnWireLocked(
    _ envelope: SyncEnvelope,
    on session: WCSession,
    allowUserInfoFallback: Bool
  ) {
    guard let payload = try? JSONEncoder().encode(envelope) else { return }

    if session.isReachable {
      session.sendMessageData(payload, replyHandler: nil) { error in
        VLog.error("sendMessageData failed: \(error.localizedDescription)")
        if allowUserInfoFallback {
          session.transferUserInfo(["payload": payload])
        }
      }
    } else if allowUserInfoFallback {
      session.transferUserInfo(["payload": payload])
    }
  }

  private func flushPendingLocked(on session: WCSession) {
    if !latestContext.isEmpty {
      pushContextLocked(latestContext, on: session)
    }
    if !pendingEnvelopes.isEmpty {
      let envelopes = pendingEnvelopes
      pendingEnvelopes.removeAll()
      for envelope in envelopes {
        let allowFallback: Bool
        if case .token = envelope { allowFallback = false } else { allowFallback = true }
        sendOnWireLocked(envelope, on: session, allowUserInfoFallback: allowFallback)
      }
    }
    if !pendingSnapshots.isEmpty {
      let snapshots = pendingSnapshots
      pendingSnapshots.removeAll()
      for snapshot in snapshots {
        transferSnapshotLocked(snapshot, on: session)
      }
    }
  }

  private func decode(_ payload: Any?) -> SyncEnvelope? {
    guard let data = payload as? Data else { return nil }
    return SharedContainer.decodeEnvelope(from: data)
  }
}

extension PhoneSyncService: WCSessionDelegate {
  func session(
    _ session: WCSession,
    activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {
    if let error {
      VLog.error("WCSession activation failed: \(error.localizedDescription)")
    }
    let isReady = activationState == .activated && session.isPaired && session.isWatchAppInstalled
    let reachable = isReady && session.isReachable
    queue.async { [weak self] in
      guard let self else { return }
      self.continuation.yield(.activated(isSupported: isReady))
      self.continuation.yield(.reachability(reachable))
      if activationState == .activated {
        self.flushPendingLocked(on: session)
      }
    }
  }

  func sessionReachabilityDidChange(_ session: WCSession) {
    let reachable = session.activationState == .activated && session.isReachable
    queue.async { [weak self] in
      self?.continuation.yield(.reachability(reachable))
    }
  }

  func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
    guard let envelope = SharedContainer.decodeEnvelope(from: messageData) else { return }
    continuation.yield(.received(envelope))
  }

  func session(
    _ session: WCSession,
    didReceiveMessageData messageData: Data,
    replyHandler: @escaping (Data) -> Void
  ) {
    if let envelope = SharedContainer.decodeEnvelope(from: messageData) {
      continuation.yield(.received(envelope))
    }
    replyHandler(Data())
  }

  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
    if let envelope = decode(userInfo["payload"]) {
      continuation.yield(.received(envelope))
    }
  }

  func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
    if let envelope = decode(applicationContext["payload"]) {
      continuation.yield(.received(envelope))
    }
    if let envelope = decode(applicationContext["active"]) {
      continuation.yield(.received(envelope))
    }
    if let envelope = decode(applicationContext["preferences"]) {
      continuation.yield(.received(envelope))
    }
  }

  func session(_ session: WCSession, didReceive file: WCSessionFile) {
    guard let envelope = SharedContainer.readEnvelope(at: file.fileURL) else { return }
    continuation.yield(.received(envelope))
  }

  func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
    if let error {
      VLog.error("fileTransfer failed: \(error.localizedDescription)")
    }
    let url = fileTransfer.file.fileURL
    queue.async { [weak self] in
      self?.inFlightSnapshotFiles.removeAll { $0 == url }
      try? FileManager.default.removeItem(at: url)
    }
  }

  #if os(iOS)
  func sessionDidBecomeInactive(_ session: WCSession) {}

  func sessionDidDeactivate(_ session: WCSession) {
    session.activate()
  }
  #endif
}
