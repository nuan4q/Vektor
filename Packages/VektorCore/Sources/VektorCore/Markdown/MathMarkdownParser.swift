import Foundation

/// A piece of an LLM answer: prose, an inline formula, or a standalone formula.
public enum MarkdownSegment: Equatable, Sendable {
  case text(String)
  case displayMath(String)
  case inlineMath(String)

  public var isMath: Bool {
    switch self {
    case .text: return false
    case .displayMath, .inlineMath: return true
    }
  }
}

/// Splits an assistant answer into prose and math without ever touching code.
///
/// Recognised delimiters, in the order they are tried:
/// `$$…$$` and `\[…\]` (display), then `$…$` and `\(…\)` (inline). Fenced code blocks
/// (``` or ~~~) and inline code spans (`…`) are copied through untouched, so a shell
/// snippet containing `$PATH` is never mistaken for an equation.
public struct MathMarkdownParser {
  public struct Options: Sendable, Equatable {
    public var parseDisplayMath: Bool
    public var parseInlineMath: Bool
    /// Rejects `$…$` candidates that look like prices (`$10`, `$1,200.50`).
    public var protectCurrency: Bool

    public init(parseDisplayMath: Bool = true, parseInlineMath: Bool = true, protectCurrency: Bool = true) {
      self.parseDisplayMath = parseDisplayMath
      self.parseInlineMath = parseInlineMath
      self.protectCurrency = protectCurrency
    }

    public static let `default` = Options()
  }

  public static func segments(from markdown: String, options: Options = .default) -> [MarkdownSegment] {
    var output: [MarkdownSegment] = []
    var pendingText = ""
    let characters = Array(markdown)
    var index = 0

    func flushText() {
      if !pendingText.isEmpty {
        output.append(.text(pendingText))
        pendingText = ""
      }
    }

    while index < characters.count {
      let character = characters[index]

      // ── Code: copied through verbatim, never scanned for math.
      if character == "`" {
        let fenceLength = runLength(in: characters, at: index, of: "`")
        let terminator = fenceLength >= 3
          ? findRun(in: characters, from: index + fenceLength, of: "`", atLeast: fenceLength)
          : findRun(in: characters, from: index + fenceLength, of: "`", atLeast: fenceLength)
        let end = terminator.map { $0 + fenceLength } ?? characters.count
        pendingText += String(characters[index..<end])
        index = end
        continue
      }

      if character == "~", runLength(in: characters, at: index, of: "~") >= 3 {
        let fenceLength = runLength(in: characters, at: index, of: "~")
        let terminator = findRun(in: characters, from: index + fenceLength, of: "~", atLeast: fenceLength)
        let end = terminator.map { $0 + fenceLength } ?? characters.count
        pendingText += String(characters[index..<end])
        index = end
        continue
      }

      // ── Display math on dollar delimiters.
      if character == "$", options.parseDisplayMath, index + 1 < characters.count, characters[index + 1] == "$" {
        if let close = findSequence(in: characters, from: index + 2, pattern: ["$", "$"]) {
          let raw = trim(String(characters[(index + 2)..<close]))
          if !raw.isEmpty {
            flushText()
            output.append(.displayMath(LaTeXNormalizer.normalize(raw)))
            index = close + 2
            continue
          }
        }
      }

      // ── Display math on LaTeX delimiters.
      if character == "\\", options.parseDisplayMath, index + 1 < characters.count, characters[index + 1] == "[" {
        if let close = findSequence(in: characters, from: index + 2, pattern: ["\\", "]"]) {
          let raw = trim(String(characters[(index + 2)..<close]))
          if !raw.isEmpty {
            flushText()
            output.append(.displayMath(LaTeXNormalizer.normalize(raw)))
            index = close + 2
            continue
          }
        }
      }

      // ── Inline math on LaTeX delimiters.
      if character == "\\", options.parseInlineMath, index + 1 < characters.count, characters[index + 1] == "(" {
        if let close = findSequence(in: characters, from: index + 2, pattern: ["\\", ")"]) {
          let raw = trim(String(characters[(index + 2)..<close]))
          if !raw.isEmpty {
            flushText()
            output.append(.inlineMath(LaTeXNormalizer.normalize(raw)))
            index = close + 2
            continue
          }
        }
      }

      // ── Inline math on dollar delimiters, with a currency guard.
      if character == "$", options.parseInlineMath {
        if let candidate = inlineCandidate(in: characters, dollarIndex: index, options: options) {
          flushText()
          output.append(.inlineMath(LaTeXNormalizer.normalize(candidate.latex)))
          index = candidate.end
          continue
        }
      }

      pendingText.append(character)
      index += 1
    }

    flushText()
    return output
  }

  // MARK: - Inline detection

  private struct InlineCandidate {
    var latex: String
    var end: Int
  }

  private static func inlineCandidate(in characters: [Character], dollarIndex: Int, options: Options) -> InlineCandidate? {
    var cursor = dollarIndex + 1
    guard cursor < characters.count else { return nil }
    let first = characters[cursor]
    if first == " " || first == "\t" || first == "\n" { return nil }

    var content = ""
    while cursor < characters.count {
      let character = characters[cursor]
      if character == "\n" { return nil }
      if character == "$" {
        guard !content.isEmpty else { return nil }
        guard let last = content.last, last != " " else { return nil }
        if options.protectCurrency {
          if cursor + 1 < characters.count, characters[cursor + 1].isNumber { return nil }
          if looksLikeCurrency(content) { return nil }
        }
        return InlineCandidate(latex: content, end: cursor + 1)
      }
      content.append(character)
      cursor += 1
    }
    return nil
  }

  private static func looksLikeCurrency(_ content: String) -> Bool {
    let trimmed = content.trimmingCharacters(in: .whitespaces)
    guard let first = trimmed.first, first.isNumber else { return false }
    // A standalone number wrapped in paired dollars like `$3$`, `$4$`, `$5$`, `$3.14$`
    // is inline math (prices in prose don't have a closing `$` right after the number).
    // Only reject multi-word prose starting with a number and no math operators, such as
    // `"$5 and $10"` or `"$10 items"`.
    if containsMathToken(trimmed) { return false }
    return trimmed.contains(" ")
  }

  private static func containsMathToken(_ content: String) -> Bool {
    for character in content {
      switch character {
      case "\\", "^", "_", "=", "+", "*", "/", "<", ">", "(", ")", "[", "]":
        return true
      default:
        continue
      }
    }
    return false
  }

  // MARK: - Scanning helpers

  private static func trim(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func runLength(in characters: [Character], at index: Int, of character: Character) -> Int {
    var length = 0
    var cursor = index
    while cursor < characters.count, characters[cursor] == character {
      length += 1
      cursor += 1
    }
    return length
  }

  private static func findRun(in characters: [Character], from index: Int, of character: Character, atLeast minimum: Int) -> Int? {
    var cursor = index
    while cursor < characters.count {
      if characters[cursor] == character {
        let length = runLength(in: characters, at: cursor, of: character)
        if length >= minimum { return cursor }
        cursor += length
      } else {
        cursor += 1
      }
    }
    return nil
  }

  private static func findSequence(in characters: [Character], from index: Int, pattern: [Character]) -> Int? {
    guard !pattern.isEmpty else { return nil }
    var cursor = index
    while cursor + pattern.count <= characters.count {
      var matched = true
      var offset = 0
      while offset < pattern.count {
        if characters[cursor + offset] != pattern[offset] {
          matched = false
          break
        }
        offset += 1
      }
      if matched { return cursor }
      cursor += 1
    }
    return nil
  }
}
