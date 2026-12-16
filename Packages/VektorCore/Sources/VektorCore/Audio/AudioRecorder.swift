import AVFoundation
import Foundation

/// Records one voice note as 16 kHz mono AAC — small enough to upload, clear enough for
/// Whisper-class models.
public final class AudioRecorder {
  public struct Recording: Sendable {
    public var url: URL
    public var duration: TimeInterval
    public var byteCount: Int
  }

  public enum RecorderError: Error, LocalizedError {
    case permissionDenied
    case couldNotStart
    case emptyRecording

    public var errorDescription: String? {
      switch self {
      case .permissionDenied:
        return "Доступ к микрофону отключён. Включите его в Настройках."
      case .couldNotStart:
        return "Микрофон сейчас занят."
      case .emptyRecording:
        return "Запись слишком короткая."
      }
    }
  }

  private var recorder: AVAudioRecorder?
  private var startedAt: Date?

  public private(set) var isRecording = false

  public init() {}

  /// Asks for the microphone once. The call is idempotent: an already granted
  /// permission returns immediately.
  public func requestPermission() async -> Bool {
    let session = AVAudioSession.sharedInstance()
    switch session.recordPermission {
    case .granted:
      return true
    case .denied:
      return false
    case .undetermined:
      return await withCheckedContinuation { continuation in
        session.requestRecordPermission { granted in
          continuation.resume(returning: granted)
        }
      }
    @unknown default:
      return false
    }
  }

  /// Starts recording to a fresh temporary file.
  @discardableResult
  public func start() throws -> URL {
    guard !isRecording else { return recorder?.url ?? FileManager.default.temporaryDirectory }

    let session = AVAudioSession.sharedInstance()
    #if os(iOS)
    try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
    #else
    try session.setCategory(.record, mode: .default)
    #endif
    try session.setActive(true)

    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("vektor-voice-\(UUID().uuidString)")
      .appendingPathExtension("m4a")

    let settings: [String: Any] = [
      AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
      AVSampleRateKey: 16_000,
      AVNumberOfChannelsKey: 1,
      AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
    ]

    let recorder = try AVAudioRecorder(url: url, settings: settings)
    recorder.isMeteringEnabled = true
    guard recorder.record() else {
      throw RecorderError.couldNotStart
    }
    self.recorder = recorder
    self.startedAt = Date()
    self.isRecording = true
    return url
  }

  /// Normalized input level in 0…1, for the composer's level meter.
  public func currentLevel() -> Double {
    guard let recorder, recorder.isRecording else { return 0 }
    recorder.updateMeters()
    let power = recorder.averagePower(forChannel: 0)
    let normalized = pow(10, power / 40)
    return min(1, max(0, Double(normalized)))
  }

  /// Stops recording and returns the finished file. Short taps are rejected.
  public func stop() throws -> Recording {
    guard let recorder else { throw RecorderError.emptyRecording }
    recorder.stop()
    isRecording = false
    self.recorder = nil

    let duration = startedAt.map { Date().timeIntervalSince($0) } ?? 0
    startedAt = nil

    let attributes = try? FileManager.default.attributesOfItem(atPath: recorder.url.path)
    let byteCount = (attributes?[.size] as? NSNumber)?.intValue ?? 0
    guard duration >= 0.4, byteCount > 1024 else {
      try? FileManager.default.removeItem(at: recorder.url)
      throw RecorderError.emptyRecording
    }

    #if os(iOS)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    #else
    try? AVAudioSession.sharedInstance().setActive(false)
    #endif

    return Recording(url: recorder.url, duration: duration, byteCount: byteCount)
  }

  public func cancel() {
    recorder?.stop()
    if let url = recorder?.url {
      try? FileManager.default.removeItem(at: url)
    }
    recorder = nil
    startedAt = nil
    isRecording = false
  }
}
