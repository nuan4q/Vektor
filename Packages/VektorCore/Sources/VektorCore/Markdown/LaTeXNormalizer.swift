import Foundation

/// Rewrites common LaTeX produced by language models into constructs the native
/// typesetter supports.
///
/// The renderer implements math mode, `cases`, matrices, `\left…\right`, accents, styles,
/// and most symbols. It does not implement `array` column specs, `\operatorname`, or
/// `\boxed`; those appear regularly in model output, and an unsupported command makes the
/// whole expression render as an empty box. The rewrites below are deliberately narrow:
/// they change only the command spelling, never the mathematics.
public enum LaTeXNormalizer {
  public static func normalize(_ latex: String) -> String {
    var text = latex
    text = normalizeArrays(text)
    text = stripDelimiterSizing(text)
    text = text.replacingOccurrences(of: "\\operatorname*", with: "\\mathrm")
    text = text.replacingOccurrences(of: "\\operatorname", with: "\\mathrm")
    text = text.replacingOccurrences(of: "\\dfrac", with: "\\frac")
    text = text.replacingOccurrences(of: "\\tfrac", with: "\\frac")
    text = text.replacingOccurrences(of: "\\implies", with: "\\Rightarrow")
    text = text.replacingOccurrences(of: "\\iff", with: "\\Leftrightarrow")
    text = normalizeBoxed(text)
    return text
  }

  /// Strips TeX delimiter-sizing prefixes (`\bigl`, `\bigr`, `\Bigl`, `\Bigr`, `\biggl`,
  /// `\biggr`, `\Biggl`, `\Biggr`, `\bigm`, `\Bigm`, `\big`, `\Big`, `\bigg`, `\Bigg`)
  /// that SwiftUIMath's parser does not implement, leaving the underlying delimiter intact.
  private static func stripDelimiterSizing(_ text: String) -> String {
    guard let regex = try? NSRegularExpression(
      pattern: "\\\\(?:Bigg|bigg|Big|big)[lrm]?(?![A-Za-z])\\s*",
      options: []
    ) else { return text }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
  }

  // MARK: - `array` environments

  /// `\begin{array}{ll}…\end{array}` → `\begin{matrix}…\end{matrix}`.
  ///
  /// The typesetter has no per-column alignment for `array`, but `matrix` shares the
  /// same row/cell layout, so the content and row structure survive intact.
  private static func normalizeArrays(_ text: String) -> String {
    guard let regex = try? NSRegularExpression(
      pattern: "\\\\begin\\{array\\}(?:\\{[^{}]*\\})?",
      options: []
    ) else { return text }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    let replaced = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "\\\\begin{matrix}")
    return replaced.replacingOccurrences(of: "\\end{array}", with: "\\end{matrix}")
  }

  // MARK: - `\boxed`

  /// `\boxed{X}` → `\overline{\underline{X}}`.
  ///
  /// The renderer has no stroked frame atom, but top and bottom rules keep the boxed
  /// formula visually distinct instead of dropping it entirely.
  private static func normalizeBoxed(_ text: String) -> String {
    let characters = Array(text)
    var output = ""
    var index = 0

    while index < characters.count {
      if matches(characters, at: index, literal: "\\boxed") {
        var cursor = index + "\\boxed".count
        while cursor < characters.count, characters[cursor] == " " { cursor += 1 }
        if cursor < characters.count, characters[cursor] == "{",
           let close = matchingBrace(characters, openingAt: cursor) {
          let inner = String(characters[(cursor + 1)..<close])
          output += "\\overline{\\underline{\(inner)}}"
          index = close + 1
          continue
        }
      }
      output.append(characters[index])
      index += 1
    }
    return output
  }

  private static func matches(_ characters: [Character], at index: Int, literal: String) -> Bool {
    let needle = Array(literal)
    guard index + needle.count <= characters.count else { return false }
    for offset in 0..<needle.count where characters[index + offset] != needle[offset] {
      return false
    }
    // Do not match the prefix of a longer command such as `\boxedx`.
    let end = index + needle.count
    if end < characters.count, characters[end].isLetter { return false }
    return true
  }

  private static func matchingBrace(_ characters: [Character], openingAt index: Int) -> Int? {
    var depth = 0
    var cursor = index
    while cursor < characters.count {
      switch characters[cursor] {
      case "{":
        depth += 1
      case "}":
        depth -= 1
        if depth == 0 { return cursor }
      default:
        break
      }
      cursor += 1
    }
    return nil
  }
}
