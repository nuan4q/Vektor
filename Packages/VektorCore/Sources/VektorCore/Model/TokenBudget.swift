import Foundation

/// Cheap, dependency-free token estimate. Good enough to keep a request inside a model's
/// context window without shipping a tokenizer.
public enum TokenEstimator {
  /// Roughly 3.6 ASCII characters or 1.8 Cyrillic characters per token, which is a
  /// deliberately conservative average for mixed Russian/English chat.
  public static func estimate(_ text: String) -> Int {
    guard !text.isEmpty else { return 0 }
    var weight = 0.0
    for scalar in text.unicodeScalars {
      weight += scalar.isASCII ? 0.28 : 0.55
    }
    return max(1, Int(weight.rounded(.up)))
  }

  public static func estimate(message: ChatMessage) -> Int {
    let content = estimate(message.wireText())
    let imageCost = message.attachments.count * 1_100
    return content + 4 + imageCost
  }

  public static func estimate(messages: [ChatMessage]) -> Int {
    messages.reduce(0) { $0 + estimate(message: $1) }
  }
}

/// Fits a conversation into a token budget by keeping the newest whole messages.
///
/// System messages are always kept at the front, and the newest dialogue message is kept
/// even when it alone exceeds the budget — sending something is better than sending an
/// empty request.
public enum ChatContextBuilder {
  public struct Result: Sendable {
    public var messages: [ChatMessage]
    public var estimatedTokens: Int
    public var omittedMessages: Int

    public var wasTrimmed: Bool { omittedMessages > 0 }
  }

  public static func fit(
    _ messages: [ChatMessage],
    limit: Int,
    reserveForAnswer: Int
  ) -> Result {
    guard limit > 0 else {
      return Result(
        messages: messages,
        estimatedTokens: TokenEstimator.estimate(messages: messages),
        omittedMessages: 0
      )
    }

    let systemMessages = messages.filter { $0.role == .system }
    let dialogue = messages.filter { $0.role != .system }
    let effectiveReserve = min(max(0, reserveForAnswer), limit / 2)
    let budget = max(128, limit - effectiveReserve)

    var used = systemMessages.reduce(0) { $0 + TokenEstimator.estimate(message: $1) }
    var kept: [ChatMessage] = []

    for message in dialogue.reversed() {
      let cost = TokenEstimator.estimate(message: message)
      if !kept.isEmpty, used + cost > budget { break }
      kept.append(message)
      used += cost
    }

    if kept.isEmpty, let newest = dialogue.last {
      kept = [newest]
      used += TokenEstimator.estimate(message: newest)
    }

    return Result(
      messages: systemMessages + kept.reversed(),
      estimatedTokens: used,
      omittedMessages: dialogue.count - kept.count
    )
  }
}
