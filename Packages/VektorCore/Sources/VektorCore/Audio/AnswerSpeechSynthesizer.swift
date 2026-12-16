import AVFoundation
import Foundation

/// Turns an answer into readable speech and speaks it.
///
/// Markdown emphasis and LaTeX are removed first: a synthesizer reading "backslash frac
/// open brace a close brace" is worse than no audio at all.
public final class AnswerSpeechSynthesizer: NSObject {
  private let synthesizer = AVSpeechSynthesizer()
  private var completion: (() -> Void)?

  public private(set) var isSpeaking = false

  public override init() {
    super.init()
    synthesizer.delegate = self
  }

  /// Speaks `text`. Any answer already speaking is replaced.
  public func speak(
    _ text: String,
    language: String? = nil,
    voiceIdentifier: String? = nil,
    rate: Float? = nil
  ) {
    let plain = SpeechTextFormatter.plainText(from: text)
    guard !plain.isEmpty else { return }

    stop()

    #if os(iOS)
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
    try? AVAudioSession.sharedInstance().setActive(true)
    #else
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
    try? AVAudioSession.sharedInstance().setActive(true)
    #endif

    let utterance = AVSpeechUtterance(string: plain)
    if let voiceIdentifier, !voiceIdentifier.isEmpty, let voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier) {
      utterance.voice = voice
    } else {
      utterance.voice = AVSpeechSynthesisVoice(language: language ?? AVSpeechSynthesisVoice.currentLanguageCode())
    }
    if let rate {
      utterance.rate = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    } else {
      utterance.rate = AVSpeechUtteranceDefaultSpeechRate
    }
    utterance.postUtteranceDelay = 0.1
    isSpeaking = true
    synthesizer.speak(utterance)
  }

  public func stop() {
    if synthesizer.isSpeaking {
      synthesizer.stopSpeaking(at: .immediate)
    }
    isSpeaking = false
  }

  public func onFinish(_ handler: (() -> Void)?) {
    completion = handler
  }
}

extension AnswerSpeechSynthesizer: AVSpeechSynthesizerDelegate {
  public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    isSpeaking = false
    completion?()
  }

  public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    isSpeaking = false
  }
}

/// Strips Markdown and math so speech sounds like a sentence, not like source code.
public enum SpeechTextFormatter {
  public static func plainText(from markdown: String) -> String {
    var text = markdown

    // Fenced code: announce it instead of reading symbols.
    text = replace(pattern: "```[\\s\\S]*?```", in: text, with: " Код. ")
    // Display math.
    text = replace(pattern: "\\$\\$[\\s\\S]*?\\$\\$", in: text, with: " формула ")
    text = replace(pattern: "\\\\\\[[\\s\\S]*?\\\\\\]", in: text, with: " формула ")
    // Inline math.
    text = replace(pattern: "\\$[^$\\n]{1,200}\\$", in: text, with: " формула ")
    text = replace(pattern: "\\\\\\([^)]{1,200}\\\\\\)", in: text, with: " формула ")
    // Inline code.
    text = replace(pattern: "`[^`\\n]{1,200}`", in: text, with: "")
    // Emphasis and headings.
    text = replace(pattern: "[#*_>]{1,6}", in: text, with: "")
    text = replace(pattern: "\\[(.+?)\\]\\((.+?)\\)", in: text, with: "$1")
    text = replace(pattern: "[ \\t]+", in: text, with: " ")
    text = replace(pattern: "\\n{3,}", in: text, with: "\n\n")

    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func replace(pattern: String, in text: String, with template: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
      return text
    }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
  }
}
