import AVFoundation
import Speech
import SwiftUI
import UIKit
import VektorCore

/// Dictation for the iPhone, using Apple's server-based `SFSpeechRecognizer`.
///
/// The tap closure is constructed in a `nonisolated static` helper so it never inherits
/// `@MainActor` isolation on the realtime audio thread.
@MainActor
final class LiveDictation: ObservableObject {
  @Published private(set) var transcript: String = ""
  @Published private(set) var isRecording: Bool = false
  @Published private(set) var audioLevel: Float = 0
  @Published var failureMessage: String?

  private var recognizer: SFSpeechRecognizer?
  private let audioEngine = AVAudioEngine()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var tapInstalled = false
  private var finalContinuation: CheckedContinuation<String, Never>?

  static func isSupported(localeIdentifier: String = "ru-RU") -> Bool {
    SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)) != nil
  }

  static var isSupported: Bool {
    isSupported(localeIdentifier: "ru-RU")
  }

  func requestAuthorization() async -> Bool {
    let speechStatus: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { status in
        continuation.resume(returning: status)
      }
    }
    guard speechStatus == .authorized else {
      failureMessage = "Распознавание речи отключено. Включите его в Настройках."
      return false
    }

    let microphoneGranted = await withCheckedContinuation { continuation in
      AVAudioSession.sharedInstance().requestRecordPermission { granted in
        continuation.resume(returning: granted)
      }
    }
    guard microphoneGranted else {
      failureMessage = "Доступ к микрофону отключён. Включите его в Настройках."
      return false
    }
    return true
  }

  /// Creates the audio tap block outside `@MainActor` isolation so CoreAudio's realtime
  /// thread never triggers actor-isolation violations.
  nonisolated static func makeTap(
    request: SFSpeechAudioBufferRecognitionRequest,
    onLevel: @escaping @Sendable (Float) -> Void
  ) -> AVAudioNodeTapBlock {
    { buffer, _ in
      request.append(buffer)
      guard let channelData = buffer.floatChannelData?[0] else { return }
      let frameCount = Int(buffer.frameLength)
      guard frameCount > 0 else { return }
      var sum: Float = 0
      for i in 0..<frameCount {
        let sample = channelData[i]
        sum += sample * sample
      }
      let rms = sqrt(sum / Float(frameCount))
      let normalized = min(1, max(0, rms * 12))
      onLevel(normalized)
    }
  }

  func start(localeIdentifier: String = "ru-RU") async {
    guard !isRecording else { return }
    guard await requestAuthorization() else { return }

    let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
    guard let recognizer, recognizer.isAvailable else {
      failureMessage = "Диктовка сейчас недоступна."
      return
    }
    self.recognizer = recognizer

    transcript = ""
    audioLevel = 0
    failureMessage = nil

    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
      try session.setActive(true, options: .notifyOthersOnDeactivation)

      let request = SFSpeechAudioBufferRecognitionRequest()
      request.shouldReportPartialResults = true
      request.taskHint = .dictation
      request.requiresOnDeviceRecognition = false
      self.request = request

      let inputNode = audioEngine.inputNode
      let format = inputNode.outputFormat(forBus: 0)
      let tap = Self.makeTap(request: request) { [weak self] level in
        DispatchQueue.main.async { [weak self] in
          self?.audioLevel = level
        }
      }
      inputNode.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap)
      tapInstalled = true

      audioEngine.prepare()
      try audioEngine.start()
      isRecording = true

      task = recognizer.recognitionTask(with: request) { [weak self] result, error in
        Task { @MainActor in
          guard let self else { return }
          if let result {
            self.transcript = result.bestTranscription.formattedString
            if result.isFinal {
              self.resolveFinalWaiter(with: self.transcript)
            }
          }
          if let error {
            // If we are waiting for final after stop(), deliver what we have without error.
            if self.finalContinuation != nil {
              self.resolveFinalWaiter(with: self.transcript)
            } else {
              self.failureMessage = error.localizedDescription
              self.finish()
            }
          }
        }
      }
    } catch {
      failureMessage = error.localizedDescription
      finish()
    }
  }

  /// Stops audio capture, flushes the final audio buffer, and waits briefly (≤ 1.5 s)
  /// for Apple's speech service to deliver the final words before cancelling.
  @discardableResult
  func stop() async -> String {
    guard isRecording || request != nil else { return transcript }

    if audioEngine.isRunning {
      audioEngine.stop()
    }
    if tapInstalled {
      audioEngine.inputNode.removeTap(onBus: 0)
      tapInstalled = false
    }
    isRecording = false
    audioLevel = 0

    request?.endAudio()

    let finalText: String = await withCheckedContinuation { continuation in
      self.finalContinuation = continuation
      Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard let self else { return }
        self.resolveFinalWaiter(with: self.transcript)
      }
    }

    finish()
    return finalText
  }

  private func resolveFinalWaiter(with text: String) {
    guard let continuation = finalContinuation else { return }
    finalContinuation = nil
    continuation.resume(returning: text)
  }

  func finish() {
    if audioEngine.isRunning {
      audioEngine.stop()
    }
    if tapInstalled {
      audioEngine.inputNode.removeTap(onBus: 0)
      tapInstalled = false
    }
    request?.endAudio()
    task?.cancel()
    request = nil
    task = nil
    isRecording = false
    audioLevel = 0
    resolveFinalWaiter(with: transcript)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  // MARK: - File-based transcription (for Apple Watch speech relay)

  enum FileTranscriptionError: Error, LocalizedError {
    case unauthorized
    case unavailable
    case empty

    var errorDescription: String? {
      switch self {
      case .unauthorized:
        return "Разрешите распознавание речи в настройках Vektor на iPhone."
      case .unavailable:
        return "Распознавание речи сейчас недоступно."
      case .empty:
        return "Речь не распознана."
      }
    }
  }

  /// Transcribes a recorded `.m4a` file from the Apple Watch using Apple's server-based
  /// `SFSpeechRecognizer` (supports `ru-RU` on iOS 17+).
  static func transcribeAudioFile(url: URL, localeIdentifier: String = "ru-RU") async throws -> String {
    let authStatus: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
      let current = SFSpeechRecognizer.authorizationStatus()
      if current != .notDetermined {
        continuation.resume(returning: current)
      } else {
        SFSpeechRecognizer.requestAuthorization { status in
          continuation.resume(returning: status)
        }
      }
    }
    guard authStatus == .authorized else {
      throw FileTranscriptionError.unauthorized
    }

    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier)),
          recognizer.isAvailable else {
      throw FileTranscriptionError.unavailable
    }

    let request = SFSpeechURLRecognitionRequest(url: url)
    request.shouldReportPartialResults = false
    request.requiresOnDeviceRecognition = false
    request.taskHint = .dictation

    return try await withCheckedThrowingContinuation { continuation in
      var resumed = false
      var task: SFSpeechRecognitionTask?
      task = recognizer.recognitionTask(with: request) { result, error in
        guard !resumed else { return }
        if let result, result.isFinal {
          resumed = true
          task = nil
          let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
          if text.isEmpty {
            continuation.resume(throwing: FileTranscriptionError.empty)
          } else {
            continuation.resume(returning: text)
          }
        } else if let error {
          resumed = true
          task = nil
          continuation.resume(throwing: error)
        }
      }
      _ = task
    }
  }
}

/// Routes every link the answer contains through a confirmation gate.
///
/// `http`, `https`, `mailto`, and `tel` open directly. Anything else — a custom scheme that
/// launches another app with parameters — is shown in full and needs an explicit tap.
struct SafeOpenURLModifier: ViewModifier {
  @State private var pendingURL: URL?

  func body(content: Content) -> some View {
    content
      .environment(\.openURL, OpenURLAction { url in
        if LinkSafety.requiresConfirmation(url) {
          pendingURL = url
          return .handled
        }
        return .systemAction
      })
      .confirmationDialog(
        "Открыть ссылку?",
        isPresented: Binding(get: { pendingURL != nil }, set: { if !$0 { pendingURL = nil } }),
        titleVisibility: .visible,
        presenting: pendingURL
      ) { url in
        Button("Открыть") {
          pendingURL = nil
          UIApplication.shared.open(url)
        }
        Button("Отмена", role: .cancel) { pendingURL = nil }
      } message: { url in
        Text(url.absoluteString)
      }
  }
}

extension View {
  func gatesExternalLinks() -> some View {
    modifier(SafeOpenURLModifier())
  }
}
