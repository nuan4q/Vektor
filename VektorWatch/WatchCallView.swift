import AVFoundation
import SwiftUI
import VektorCore
import WatchKit

/// Universal Call Mode on Apple Watch:
/// Tap to call → talk naturally → pause ~1.3s → AI answers by voice →
/// start speaking at any time to interrupt (barge-in) or tap "Перебить".
/// Works with any configured gateway (Apple Speech Relay / Whisper + AVSpeechSynthesizer).
@MainActor
final class WatchCallController: ObservableObject {
  enum Phase: Equatable {
    case idle
    case listening
    case thinking
    case speaking
    case error(String)

    var title: String {
      switch self {
      case .idle: return "Готов"
      case .listening: return "Слушаю…"
      case .thinking: return "Думаю…"
      case .speaking: return "Говорю…"
      case .error: return "Ошибка"
      }
    }
  }

  @Published private(set) var phase: Phase = .idle
  @Published private(set) var audioLevel: Double = 0
  @Published private(set) var lastUserText: String = ""
  @Published private(set) var lastReplyText: String = ""

  private let store: WatchStore
  private let conversationID: UUID
  private let recorder = AudioRecorder()
  private let synthesizer = AnswerSpeechSynthesizer()

  private var vadTask: Task<Void, Never>?
  private var turnTask: Task<Void, Never>?
  private var bargeInEngine: AVAudioEngine?
  private var isActive = false

  init(store: WatchStore, conversationID: UUID) {
    self.store = store
    self.conversationID = conversationID
  }

  func start() {
    guard !isActive else { return }
    isActive = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      let granted = await self.recorder.requestPermission()
      guard granted else {
        self.phase = .error("Нет доступа к микрофону.")
        return
      }
      self.beginListening()
    }
  }

  func endCall() {
    isActive = false
    vadTask?.cancel()
    vadTask = nil
    turnTask?.cancel()
    turnTask = nil
    stopBargeInMonitor()
    recorder.cancel()
    synthesizer.stop()
    phase = .idle
    audioLevel = 0
  }

  /// Manual or automatic barge-in: immediately stops AI speech/request and listens to the user.
  func interruptAndListen() {
    guard isActive else { return }
    turnTask?.cancel()
    turnTask = nil
    stopBargeInMonitor()
    synthesizer.stop()
    if store.preferences.hapticsEnabled {
      WKInterfaceDevice.current().play(.click)
    }
    beginListening()
  }

  private func beginListening() {
    guard isActive else { return }
    stopBargeInMonitor()
    synthesizer.stop()
    vadTask?.cancel()

    do {
      _ = try recorder.start()
      phase = .listening
      if store.preferences.hapticsEnabled {
        WKInterfaceDevice.current().play(.start)
      }
    } catch {
      phase = .error((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
      return
    }

    // Simple energy-based VAD: detect speech start, then finish after ~1.3s of silence.
    vadTask = Task { @MainActor [weak self] in
      var speechTicks = 0
      var silenceTicks = 0
      var totalTicks = 0

      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 80_000_000)
        guard let self, self.isActive, self.phase == .listening else { return }
        totalTicks += 1
        let level = self.recorder.currentLevel()
        self.audioLevel = level

        if level > 0.06 {
          speechTicks += 1
          silenceTicks = 0
        } else if speechTicks >= 3 {
          silenceTicks += 1
        }

        // Stop after ~1.3s silence once user spoke, or cap at 20s per turn.
        if (speechTicks >= 3 && silenceTicks >= 16) || totalTicks >= 250 {
          self.finishListeningTurn()
          return
        }
      }
    }
  }

  /// Immediately finishes the current recording and sends it to AI.
  func finishListeningTurn() {
    guard isActive, phase == .listening else { return }
    vadTask?.cancel()
    vadTask = nil
    audioLevel = 0

    let recording: AudioRecorder.Recording
    do {
      recording = try recorder.stop()
    } catch {
      // Too short — keep listening cleanly.
      beginListening()
      return
    }

    phase = .thinking
    turnTask?.cancel()
    turnTask = Task { @MainActor [weak self] in
      defer { try? FileManager.default.removeItem(at: recording.url) }
      guard let self, self.isActive else { return }
      do {
        let userText = try await self.store.transcribeRecordedFile(url: recording.url)
        guard self.isActive, !Task.isCancelled else { return }
        self.lastUserText = userText

        let reply = try await self.store.performCallTurn(userText, in: self.conversationID)
        guard self.isActive, !Task.isCancelled else { return }
        self.lastReplyText = reply
        self.speakReply(reply)
      } catch {
        guard self.isActive, !Task.isCancelled else { return }
        self.phase = .error((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
      }
    }
  }

  private func speakReply(_ text: String) {
    guard isActive else { return }
    phase = .speaking
    synthesizer.onFinish { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isActive, self.phase == .speaking else { return }
        self.stopBargeInMonitor()
        self.beginListening()
      }
    }

    let locale = store.preferences.dictationLocale.isEmpty ? "ru-RU" : store.preferences.dictationLocale
    synthesizer.speak(text, language: locale)
    startBargeInMonitor()
  }

  /// Monitors microphone with `.voiceChat` hardware echo cancellation while AI is speaking;
  /// if the user starts talking loudly enough for ~240ms, interrupts AI immediately.
  private func startBargeInMonitor() {
    stopBargeInMonitor()
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .voiceChat)
      try session.setActive(true)

      let engine = AVAudioEngine()
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      guard format.sampleRate > 0 else { return }

      var loudFrames = 0
      let tap = Self.makeBargeInTap { [weak self] rms in
        DispatchQueue.main.async { [weak self] in
          guard let self, self.isActive, self.phase == .speaking else { return }
          self.audioLevel = Double(min(1, rms * 10))
          if rms > 0.08 {
            loudFrames += 1
            if loudFrames >= 4 {
              self.interruptAndListen()
            }
          } else {
            loudFrames = max(0, loudFrames - 1)
          }
        }
      }
      input.installTap(onBus: 0, bufferSize: 1024, format: format, block: tap)
      engine.prepare()
      try engine.start()
      bargeInEngine = engine
    } catch {
      // Barge-in is best-effort; manual "Перебить" button always works.
    }
  }

  private func stopBargeInMonitor() {
    if let engine = bargeInEngine {
      if engine.isRunning { engine.stop() }
      engine.inputNode.removeTap(onBus: 0)
      bargeInEngine = nil
    }
  }

  nonisolated private static func makeBargeInTap(onRMS: @escaping @Sendable (Float) -> Void) -> AVAudioNodeTapBlock {
    { buffer, _ in
      guard let data = buffer.floatChannelData?[0] else { return }
      let count = Int(buffer.frameLength)
      guard count > 0 else { return }
      var sum: Float = 0
      for i in 0..<count {
        let s = data[i]
        sum += s * s
      }
      onRMS(sqrt(sum / Float(count)))
    }
  }
}

struct WatchCallView: View {
  @EnvironmentObject private var store: WatchStore
  @Environment(\.vektorAccent) private var accent
  @Environment(\.dismiss) private var dismiss

  @StateObject private var controller: WatchCallController

  init(store: WatchStore, conversationID: UUID) {
    _controller = StateObject(wrappedValue: WatchCallController(store: store, conversationID: conversationID))
  }

  private var orbColor: Color {
    switch controller.phase {
    case .listening: return accent
    case .thinking: return Color.white.opacity(0.45)
    case .speaking: return VektorTheme.success
    case .error: return VektorTheme.danger
    case .idle: return Color.white.opacity(0.25)
    }
  }

  var body: some View {
    VStack(spacing: 10) {
      Spacer(minLength: 2)

      ZStack {
        Circle()
          .fill(orbColor.opacity(0.22))
          .frame(
            width: 58 + CGFloat(controller.audioLevel * 22),
            height: 58 + CGFloat(controller.audioLevel * 22)
          )
          .animation(.easeOut(duration: 0.12), value: controller.audioLevel)

        Circle()
          .fill(orbColor)
          .frame(width: 44, height: 44)

        Image(systemName: iconForPhase)
          .font(.body.weight(.semibold))
          .foregroundStyle(.white)
      }

      Text(controller.phase.title)
        .font(.system(.headline, design: .serif).weight(.semibold))
        .foregroundStyle(.white)

      if case .error(let msg) = controller.phase {
        Text(msg)
          .font(.caption2)
          .foregroundStyle(VektorTheme.danger)
          .multilineTextAlignment(.center)
          .lineLimit(2)
      } else if !controller.lastReplyText.isEmpty && controller.phase == .speaking {
        Text(controller.lastReplyText)
          .font(.caption2)
          .foregroundStyle(VektorTheme.textSecondary)
          .lineLimit(2)
          .multilineTextAlignment(.center)
      } else if !controller.lastUserText.isEmpty && controller.phase == .thinking {
        Text(controller.lastUserText)
          .font(.caption2)
          .foregroundStyle(VektorTheme.textSecondary)
          .lineLimit(2)
          .multilineTextAlignment(.center)
      }

      Spacer(minLength: 2)

      HStack(spacing: 10) {
        Button {
          if controller.phase == .listening {
            controller.finishListeningTurn()
          } else {
            controller.interruptAndListen()
          }
        } label: {
          Image(systemName: controller.phase == .listening ? "arrow.up" : "mic.fill")
            .font(.footnote.weight(.bold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(Color(hex: "242220"), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(controller.phase == .listening ? "Отправить сейчас" : "Перебить и сказать")

        Button {
          controller.endCall()
          dismiss()
        } label: {
          Image(systemName: "phone.down.fill")
            .font(.footnote.weight(.bold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(VektorTheme.danger, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Завершить звонок")
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(Color.black.ignoresSafeArea())
    .onAppear {
      controller.start()
    }
    .onDisappear {
      controller.endCall()
    }
  }

  private var iconForPhase: String {
    switch controller.phase {
    case .listening: return "waveform"
    case .thinking: return "ellipsis"
    case .speaking: return "speaker.wave.2.fill"
    case .error: return "exclamationmark"
    case .idle: return "phone.fill"
    }
  }
}
