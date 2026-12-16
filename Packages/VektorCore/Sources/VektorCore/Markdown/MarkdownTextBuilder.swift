import Foundation
import SwiftUI

/// Converts one prose run into a styled `AttributedString`.
///
/// `AttributedString(markdown:)` is the only Markdown renderer in the app: no
/// third-party parser, no WebView. It is used per run so inline formulas can be pulled
/// out first.
public enum MarkdownTextBuilder {
  public static func attributed(_ source: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      interpretedSyntax: .inlineOnlyPreservingWhitespace,
      failurePolicy: .returnPartiallyParsedIfPossible
    )
    if let attributed = try? AttributedString(markdown: source, options: options) {
      return attributed
    }
    return AttributedString(source)
  }

  /// Splits prose into flow items: single words (with trailing whitespace removed) and
  /// soft line breaks marked by `\n`.
  ///
  /// The whole run is parsed once, before it is split, so emphasis and code spans that
  /// cross a space (`**важная мысль**`, `` `swift build` ``) keep their attributes.
  /// Parsing word by word used to leave the literal `**` markers in the bubble whenever
  /// a paragraph also contained inline math.
  public static func flowWords(_ source: String) -> [AttributedString] {
    guard !source.isEmpty else { return [] }
    let attributed = attributed(source)
    var words: [AttributedString] = []
    var start = attributed.startIndex
    var index = attributed.startIndex

    func flush(upTo end: AttributedString.Index) {
      guard start < end else { return }
      words.append(AttributedString(attributed[start..<end]))
    }

    while index < attributed.endIndex {
      let character = attributed.characters[index]
      if character == " " || character == "\t" {
        flush(upTo: index)
        start = attributed.index(afterCharacter: index)
      } else if character == "\n" {
        flush(upTo: index)
        words.append(AttributedString("\n"))
        start = attributed.index(afterCharacter: index)
      }
      index = attributed.index(afterCharacter: index)
    }
    flush(upTo: attributed.endIndex)
    return words
  }
}
