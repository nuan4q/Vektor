import Foundation
import VektorCore
import WatchConnectivity

/// Watch half of the bridge. Serializes all mutable state and delivers inbound events
/// through a single ordered `AsyncStream<Event>`.
final class WatchSyncService: NSObject {
  enum Event: Sendable {
    case reachability(Bool)
    case received(SyncEnvelope)
  }

  let events: AsyncStream<Event>
  private let continuation: AsyncStream<Event>.Continuation

  private let queue = DispatchQueue(label: "com.vektor.watchSync")
  private var session: WCSession?
  private var pendingEnvelopes: [SyncEnvelope] = []
  private var inFlightFiles: [URL] = []

  var isReachable: Bool {
    queue.sync {
      guard let session, session.activationState == .activated else { return false }
      return session.isReachable
    }
  }

  override init() {
    var captured: AsyncStream<Event>.Continuation!
    self.events = AsyncStream<Event> { continuation in
      captured = continuation
    }
    self.continuation = captured
    super.init()
  }

  func activate() {
    queue.async { [weak self] in
      guard let self else { return }
      guard WCSession.isSupported() else { return }
      let session = WCSession.default
      session.delegate = self
      session.activate()
      self.session = session
    }
  }

  func requestRefresh() {
    enqueueOrSend(.requestRefresh)
  }

  func adoptGateway(_ identifier: UUID) {
    enqueueOrSend(.adoptedActiveGateway(identifier))
  }

  func adoptModel(_ model: String, gatewayID: UUID) {
    enqueueOrSend(.adoptedModel(gatewayID: gatewayID, model: model))
  }

  func shareMessage(_ message: ChatMessage, conversationID: UUID) {
    enqueueOrSend(.message(conversationID: conversationID, message: message))
  }

  func requestConversation(_ identifier: UUID) {
    enqueueOrSend(.requestConversation(identifier))
  }

  func deleteConversation(_ identifier: UUID) {
    enqueueOrSend(.deletedConversation(identifier))
  }

  func deleteAllConversations() {
    enqueueOrSend(.deletedAllConversations)
  }

  func shareWatchPreferences(_ preferences: WatchPreferences) {
    enqueueOrSend(.watchPreferences(preferences))
  }

  /// Relays a recorded `.m4a` clip to the paired iPhone for Apple Speech transcription (`ru-RU`).
  /// Uses inline `sendMessageData` when reachable and ≤ 50 KB, or `transferFile` otherwise.
  func sendSpeechRelayRequest(requestID: UUID, audioData: Data, locale: String) {
    queue.async { [weak self] in
      guard let self else { return }
      let envelope = SyncEnvelope.speechRelayRequest(requestID: requestID, audio: audioData, locale: locale)
      guard let session = self.session, session.activationState == .activated else { return }
      guard let payload = try? JSONEncoder().encode(envelope) else { return }

      if session.isReachable && audioData.count <= 50 * 1024 {
        session.sendMessageData(payload, replyHandler: nil) { [weak self] error in
          VLog.error("speech relay sendMessageData failed, falling back to file: \(error.localizedDescription)")
          self?.queue.async { [weak self] in
            self?.transferSpeechFileLocked(payload: payload, requestID: requestID, on: session)
          }
        }
      } else {
        self.transferSpeechFileLocked(payload: payload, requestID: requestID, on: session)
      }
    }
  }

  private func transferSpeechFileLocked(payload: Data, requestID: UUID, on session: WCSession) {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("vektor-speech-\(requestID.uuidString).json")
    do {
      try payload.write(to: url, options: .atomic)
      inFlightFiles.append(url)
      session.transferFile(url, metadata: ["kind": "speechRelay", "requestID": requestID.uuidString])
    } catch {
      VLog.error("speech relay file write failed: \(error.localizedDescription)")
    }
  }

  private func enqueueOrSend(_ envelope: SyncEnvelope) {
    queue.async { [weak self] in
      guard let self else { return }
      guard let session = self.session, session.activationState == .activated else {
        self.pendingEnvelopes.append(envelope)
        return
      }
      self.sendLocked(envelope, on: session)
    }
  }

  private func sendLocked(_ envelope: SyncEnvelope, on session: WCSession) {
    guard let payload = try? JSONEncoder().encode(envelope) else { return }

    if session.isReachable {
      session.sendMessageData(payload, replyHandler: nil) { error in
        VLog.error("watch send failed: \(error.localizedDescription)")
        session.transferUserInfo(["payload": payload])
      }
    } else {
      session.transferUserInfo(["payload": payload])
    }
  }

  private func flushPendingLocked(on session: WCSession) {
    guard !pendingEnvelopes.isEmpty else { return }
    let envelopes = pendingEnvelopes
    pendingEnvelopes.removeAll()
    for envelope in envelopes {
      sendLocked(envelope, on: session)
    }
  }

  private func apply(applicationContext: [String: Any]) {
    // Preserve strict order: gateways → activeGateway → preferences → tokens.
    if let data = applicationContext["payload"] as? Data,
       let envelope = SharedContainer.decodeEnvelope(from: data) {
      continuation.yield(.received(envelope))
    }
    if let data = applicationContext["active"] as? Data,
       let envelope = SharedContainer.decodeEnvelope(from: data) {
      continuation.yield(.received(envelope))
    }
    if let data = applicationContext["preferences"] as? Data,
       let envelope = SharedContainer.decodeEnvelope(from: data) {
      continuation.yield(.received(envelope))
    }
    if let data = applicationContext["presets"] as? Data,
       let envelope = SharedContainer.decodeEnvelope(from: data) {
      continuation.yield(.received(envelope))
    }
    if let tavilyKey = applicationContext["tavilyKey"] as? String {
      continuation.yield(.received(.tavilyKey(tavilyKey.isEmpty ? nil : tavilyKey)))
    }
    if let tokens = applicationContext["tokens"] as? [String: String] {
      for (rawID, token) in tokens {
        if let id = UUID(uuidString: rawID), !token.isEmpty {
          continuation.yield(.received(.token(gatewayID: id, token: token)))
        }
      }
    }
  }
}

extension WatchSyncService: WCSessionDelegate {
  func session(
    _ session: WCSession,
    activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {
    if let error {
      VLog.error("WCSession activation failed: \(error.localizedDescription)")
    }
    let reachable = activationState == .activated && session.isReachable
    queue.async { [weak self] in
      guard let self else { return }
      self.continuation.yield(.reachability(reachable))
      if activationState == .activated {
        self.apply(applicationContext: session.receivedApplicationContext)
        self.flushPendingLocked(on: session)
        self.sendLocked(.requestRefresh, on: session)
      }
    }
  }

  func sessionReachabilityDidChange(_ session: WCSession) {
    let reachable = session.activationState == .activated && session.isReachable
    queue.async { [weak self] in
      guard let self else { return }
      self.continuation.yield(.reachability(reachable))
      if reachable {
        self.sendLocked(.requestRefresh, on: session)
      }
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
    guard let data = userInfo["payload"] as? Data,
          let envelope = SharedContainer.decodeEnvelope(from: data) else { return }
    continuation.yield(.received(envelope))
  }

  func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
    apply(applicationContext: applicationContext)
  }

  func session(_ session: WCSession, didReceive file: WCSessionFile) {
    guard let envelope = SharedContainer.readEnvelope(at: file.fileURL) else { return }
    continuation.yield(.received(envelope))
  }

  func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
    if let error {
      VLog.error("watch fileTransfer failed: \(error.localizedDescription)")
    }
    let url = fileTransfer.file.fileURL
    queue.async { [weak self] in
      self?.inFlightFiles.removeAll { $0 == url }
      try? FileManager.default.removeItem(at: url)
    }
  }
}
