import Foundation

/// One block of CommonMark-flavoured Markdown that Vektor renders.
///
/// The parser is deliberately small and allocation-friendly: it recognises the block
/// constructs language models actually emit (headings, lists, quotes, rules, fenced code,
/// pipe tables, paragraphs) and leaves inline styling to `AttributedString(markdown:)`.
public enum MarkdownBlock: Equatable, Sendable {
  public enum TableAlignment: String, Sendable {
    case leading
    case center
    case trailing
  }

  case heading(level: Int, text: String)
  case paragraph(String)
  case listItem(marker: String, indent: Int, text: String)
  case quote(String)
  case code(language: String?, code: String)
  case table(header: [String], alignments: [TableAlignment], rows: [[String]])
  case image(alt: String, url: String)
  case rule
}

public enum MarkdownBlockParser {
  public static func parse(_ markdown: String) -> [MarkdownBlock] {
    let lines = markdown.components(separatedBy: "\n")
    var blocks: [MarkdownBlock] = []
    var paragraph: [String] = []
    var index = 0

    func flushParagraph() {
      let text = paragraph.joined(separator: "\n")
      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        blocks.append(.paragraph(text))
      }
      paragraph.removeAll()
    }

    while index < lines.count {
      let line = lines[index]
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      // Fenced code: keep every following line verbatim until the closing fence.
      if let fence = fenceMarker(trimmed) {
        flushParagraph()
        let rawLang = String(trimmed.dropFirst(fence.count))
          .trimmingCharacters(in: .whitespacesAndNewlines)
          .components(separatedBy: .whitespaces)
          .first ?? ""
        let language = rawLang.isEmpty ? nil : rawLang.lowercased()
        var code: [String] = []
        index += 1
        while index < lines.count {
          let candidate = lines[index].trimmingCharacters(in: .whitespaces)
          if candidate.hasPrefix(fence), candidate.dropFirst(fence.count).trimmingCharacters(in: .whitespaces).isEmpty {
            break
          }
          code.append(lines[index])
          index += 1
        }
        if index < lines.count { index += 1 }
        if !code.isEmpty {
          blocks.append(.code(language: language, code: code.joined(separator: "\n")))
        }
        continue
      }

      if trimmed.isEmpty {
        flushParagraph()
        index += 1
        continue
      }

      // Pipe table: header row + `|---|:--:|` separator + body rows.
      if trimmed.contains("|"), index + 1 < lines.count, isTableSeparator(lines[index + 1]) {
        flushParagraph()
        let header = splitTableRow(trimmed)
        let alignments = tableAlignments(lines[index + 1])
        var rows: [[String]] = []
        index += 2
        while index < lines.count {
          let rowLine = lines[index].trimmingCharacters(in: .whitespaces)
          guard rowLine.contains("|"), !rowLine.isEmpty else { break }
          rows.append(splitTableRow(rowLine))
          index += 1
        }
        blocks.append(.table(header: header, alignments: alignments, rows: rows))
        continue
      }

      if let heading = parseHeading(trimmed) {
        flushParagraph()
        blocks.append(heading)
        index += 1
        continue
      }

      if isRule(trimmed) {
        flushParagraph()
        blocks.append(.rule)
        index += 1
        continue
      }

      if let image = parseImage(trimmed) {
        flushParagraph()
        blocks.append(image)
        index += 1
        continue
      }

      if trimmed.hasPrefix(">") {
        flushParagraph()
        var quote: [String] = []
        while index < lines.count {
          let candidate = lines[index].trimmingCharacters(in: .whitespaces)
          guard candidate.hasPrefix(">") else { break }
          quote.append(String(candidate.dropFirst()).trimmingCharacters(in: .whitespaces))
          index += 1
        }
        blocks.append(.quote(quote.joined(separator: "\n")))
        continue
      }

      if let item = parseListItem(line) {
        flushParagraph()
        blocks.append(item)
        index += 1
        continue
      }

      // Plain paragraph line; keep soft line breaks as spaces.
      paragraph.append(trimmed)
      index += 1
    }

    flushParagraph()
    return blocks
  }

  // MARK: - Line recognisers

  private static func fenceMarker(_ trimmed: String) -> String? {
    guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
    let run = trimmed.prefix { $0 == first }.count
    return run >= 3 ? String(repeating: String(first), count: run) : nil
  }

  private static func parseHeading(_ trimmed: String) -> MarkdownBlock? {
    let hashes = trimmed.prefix { $0 == "#" }.count
    guard hashes > 0, hashes <= 6 else { return nil }
    let rest = trimmed.dropFirst(hashes)
    guard rest.first == " " || rest.first == "\t" else { return nil }
    return .heading(
      level: hashes,
      text: rest.trimmingCharacters(in: .whitespaces)
    )
  }

  private static func parseListItem(_ line: String) -> MarkdownBlock? {
    let indent = line.prefix { $0 == " " || $0 == "\t" }.count
    let content = line.dropFirst(indent)
    guard let first = content.first else { return nil }

    if first == "-" || first == "*" || first == "+" {
      let rest = content.dropFirst()
      guard rest.first == " " else { return nil }
      var text = rest.trimmingCharacters(in: .whitespaces)
      var marker = "•"
      let lowered = text.lowercased()
      if lowered.hasPrefix("[ ] ") {
        marker = "☐"
        text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces)
      } else if lowered.hasPrefix("[x] ") {
        marker = "☑"
        text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces)
      }
      return .listItem(marker: marker, indent: indent, text: text)
    }

    let digits = content.prefix { $0.isNumber }
    if !digits.isEmpty, digits.count <= 3 {
      var rest = content.dropFirst(digits.count)
      guard let punctuation = rest.first, punctuation == "." || punctuation == ")" else { return nil }
      rest = rest.dropFirst()
      guard rest.first == " " else { return nil }
      return .listItem(
        marker: "\(digits).",
        indent: indent,
        text: rest.trimmingCharacters(in: .whitespaces)
      )
    }

    return nil
  }

  private static func parseImage(_ trimmed: String) -> MarkdownBlock? {
    guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")"), let altEnd = trimmed.firstIndex(of: "]") else {
      return nil
    }
    let altStart = trimmed.index(trimmed.startIndex, offsetBy: 2)
    let alt = String(trimmed[altStart..<altEnd])
    let rest = trimmed[trimmed.index(after: altEnd)...]
    guard rest.hasPrefix("("), rest.hasSuffix(")") else { return nil }
    let url = String(rest.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
    guard !url.isEmpty else { return nil }
    return .image(alt: alt, url: url)
  }

  private static func isRule(_ trimmed: String) -> Bool {
    let stripped = trimmed.replacingOccurrences(of: " ", with: "")
    guard stripped.count >= 3, let first = stripped.first, "-*_".contains(first) else { return false }
    return stripped.allSatisfy { $0 == first }
  }

  // MARK: - Tables

  private static func isTableSeparator(_ line: String) -> Bool {
    let cells = splitTableRow(line.trimmingCharacters(in: .whitespaces))
    guard !cells.isEmpty else { return false }
    return cells.allSatisfy { cell in
      let value = cell.replacingOccurrences(of: " ", with: "")
      guard value.count >= 3 else { return false }
      let core = value.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
      return !core.isEmpty && core.allSatisfy { $0 == "-" }
    }
  }

  private static func tableAlignments(_ line: String) -> [MarkdownBlock.TableAlignment] {
    splitTableRow(line.trimmingCharacters(in: .whitespaces)).map { cell in
      let value = cell.replacingOccurrences(of: " ", with: "")
      let leading = value.hasPrefix(":")
      let trailing = value.hasSuffix(":")
      if leading && trailing { return .center }
      if trailing { return .trailing }
      return .leading
    }
  }

  private static func splitTableRow(_ line: String) -> [String] {
    var cells: [String] = []
    var current = ""
    var escaped = false

    for character in line {
      if escaped {
        current.append(character)
        escaped = false
        continue
      }
      if character == "\\" {
        escaped = true
        current.append(character)
        continue
      }
      if character == "|" {
        cells.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
        continue
      }
      current.append(character)
    }
    cells.append(current.trimmingCharacters(in: .whitespaces))

    if cells.first?.isEmpty == true { cells.removeFirst() }
    if cells.last?.isEmpty == true { cells.removeLast() }
    return cells
  }
}
