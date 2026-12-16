import Foundation
import SwiftUI
import SwiftUIMath
#if canImport(UIKit)
import UIKit
#endif

/// The single Markdown + LaTeX renderer for Vektor, used by iPhone message bubbles and
/// by the Apple Watch transcript.
///
/// Block constructs (headings, lists, quotes, rules, pipe tables, fenced code) are parsed
/// first; inline text then goes through `AttributedString(markdown:)` and LaTeX segments
/// through `InlineMathFlowLayout`. Display formulas get their own width-aware container
/// so a wide matrix can be scrolled on a 41 mm watch instead of being clipped.
public struct NativeMathMarkdownView: View {
  public struct Style {
    public var textFont: Font
    public var inlineMathFontSize: CGFloat
    public var displayMathFontSize: CGFloat
    public var textColor: Color
    public var secondaryTextColor: Color
    public var blockSpacing: CGFloat
    public var flowSpacing: CGFloat
    public var codeBackground: Color
    public var selectable: Bool
    /// Inline formulas wider than this become a standalone, scrollable display formula.
    public var maximumInlineMathWidth: CGFloat
    /// Width given to a table cell that contains a formula, so it can wrap.
    public var tableCellMathWidth: CGFloat
    /// Maximum width of a standalone Markdown image.
    public var maximumImageWidth: CGFloat

    public init(
      textFont: Font = .body,
      inlineMathFontSize: CGFloat = 17,
      displayMathFontSize: CGFloat = 22,
      textColor: Color = .primary,
      secondaryTextColor: Color = .secondary,
      blockSpacing: CGFloat = 10,
      flowSpacing: CGFloat = 4,
      codeBackground: Color = Color.secondary.opacity(0.14),
      selectable: Bool = true,
      maximumInlineMathWidth: CGFloat = 300,
      tableCellMathWidth: CGFloat = 240,
      maximumImageWidth: CGFloat = 300
    ) {
      self.textFont = textFont
      self.inlineMathFontSize = inlineMathFontSize
      self.displayMathFontSize = displayMathFontSize
      self.textColor = textColor
      self.secondaryTextColor = secondaryTextColor
      self.blockSpacing = blockSpacing
      self.flowSpacing = flowSpacing
      self.codeBackground = codeBackground
      self.selectable = selectable
      self.maximumInlineMathWidth = maximumInlineMathWidth
      self.tableCellMathWidth = tableCellMathWidth
      self.maximumImageWidth = maximumImageWidth
    }

    /// iPhone chat bubble.
    public static let chat = Style()

    /// Watch transcript: body type is 16 pt on watchOS, and formulas must stay compact.
    public static let watch = Style.watch(textSizeStep: 0, useSerif: false)

    /// Watch transcript with explicit text & formula scaling (`step` in `-2...3`),
    /// avoiding watchOS's inconsistent `.dynamicTypeSize` clamping.
    public static func watch(textSizeStep: Int, useSerif: Bool = false) -> Style {
      let clamped = min(3, max(-2, textSizeStep))
      let sizes: [CGFloat] = [12, 13.5, 15, 17, 19, 21]
      let baseSize = sizes[clamped + 2]
      return Style(
        textFont: .system(size: baseSize, design: useSerif ? .serif : .default),
        inlineMathFontSize: baseSize,
        displayMathFontSize: baseSize + 3,
        textColor: .white,
        secondaryTextColor: Color.white.opacity(0.68),
        blockSpacing: clamped <= -1 ? 6 : 8,
        flowSpacing: 3,
        selectable: false,
        maximumInlineMathWidth: 130,
        tableCellMathWidth: 130,
        maximumImageWidth: 150
      )
    }
  }

  private enum Block {
    case heading(level: Int, content: Content)
    case paragraph(Content)
    case listItem(marker: String, indent: Int, content: Content)
    case quote(Content)
    case code(language: String?, code: String)
    case table(header: [Content], alignments: [MarkdownBlock.TableAlignment], rows: [[Content]])
    case image(alt: String, url: String)
    case rule
    case display(String)
  }

  private enum Content {
    case prose(String)
    case flow([MarkdownSegment])
  }

  private enum FlowItem {
    case word(AttributedString)
    case math(String)
    case lineBreak
  }

  private final class BlocksBox: NSObject {
    let blocks: [Block]

    init(_ blocks: [Block]) {
      self.blocks = blocks
    }
  }

  /// A streamed message is re-created by SwiftUI often; parsing and measuring every
  /// formula again on each pass is the most expensive part of the bubble. The cache is
  /// keyed by the exact Markdown and the style values that affect block construction.
  private static let blocksCache: NSCache<NSString, BlocksBox> = {
    let cache = NSCache<NSString, BlocksBox>()
    cache.countLimit = 60
    return cache
  }()

  private let style: Style
  private let blocks: [Block]

  public init(_ markdown: String, style: Style = .chat) {
    self.style = style
    let key = Self.cacheKey(markdown: markdown, style: style)
    if let cached = Self.blocksCache.object(forKey: key as NSString) {
      self.blocks = cached.blocks
    } else {
      let parsed = Self.makeBlocks(from: markdown, style: style)
      Self.blocksCache.setObject(BlocksBox(parsed), forKey: key as NSString)
      self.blocks = parsed
    }
  }

  private static func cacheKey(markdown: String, style: Style) -> String {
    var parts: [String] = []
    parts.append(markdown)
    parts.append("\(style.inlineMathFontSize)")
    parts.append("\(style.displayMathFontSize)")
    parts.append("\(style.maximumInlineMathWidth)")
    parts.append("\(style.tableCellMathWidth)")
    parts.append("\(style.maximumImageWidth)")
    parts.append("\(style.blockSpacing)")
    parts.append("\(style.flowSpacing)")
    return parts.joined(separator: "|")
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: style.blockSpacing) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { entry in
        view(for: entry.element)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  // MARK: - Blocks

  @ViewBuilder
  private func view(for block: Block) -> some View {
    switch block {
    case .heading(let level, let content):
      contentView(content, font: headingFont(level))
        .padding(.top, level == 1 ? 4 : 2)

    case .paragraph(let content):
      contentView(content)

    case .listItem(let marker, let indent, let content):
      HStack(alignment: .top, spacing: 6) {
        Text(marker)
          .font(style.textFont)
          .foregroundStyle(style.secondaryTextColor)
          .frame(minWidth: 18, alignment: .trailing)
        contentView(content)
      }
      .padding(.leading, CGFloat(indent) * 6)

    case .quote(let content):
      contentView(content, color: style.secondaryTextColor)
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
          RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(style.secondaryTextColor.opacity(0.45))
            .frame(width: 3)
        }

    case .code(let language, let code):
      MarkdownCodeBlockView(language: language, code: code, style: style)

    case .table(let header, let alignments, let rows):
      tableBlock(header: header, alignments: alignments, rows: rows)

    case .image(let alt, let url):
      imageBlock(alt: alt, url: url)

    case .rule:
      Divider()
        .padding(.vertical, 2)

    case .display(let latex):
      displayBlock(latex)
    }
  }

  // MARK: - Content

  @ViewBuilder
  private func contentView(_ content: Content, font: Font? = nil, color: Color? = nil) -> some View {
    switch content {
    case .prose(let text):
      Text(MarkdownTextBuilder.attributed(text))
        .font(font ?? style.textFont)
        .foregroundStyle(color ?? style.textColor)
        .modifier(SelectableTextModifier(enabled: style.selectable))

    case .flow(let segments):
      InlineMathFlowLayout(horizontalSpacing: style.flowSpacing, verticalSpacing: style.flowSpacing + 2) {
        ForEach(Array(flowItems(for: segments).enumerated()), id: \.offset) { _, item in
          switch item {
          case .word(let word):
            Text(word)
              .font(font ?? style.textFont)
              .foregroundStyle(color ?? style.textColor)
              .fixedSize()
          case .math(let latex):
            mathItem(latex)
          case .lineBreak:
            Color.clear
              .frame(width: 0, height: 0)
              .flowLineBreak()
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder
  private func mathItem(_ latex: String) -> some View {
    if Math.canRender(latex) {
      Math(latex)
        .mathTypesettingStyle(.text)
        .mathFont(Math.Font(name: .latinModern, size: style.inlineMathFontSize))
        .foregroundStyle(style.textColor)
    } else {
      // Unsupported command: showing the source beats an invisible formula.
      Text(verbatim: latex)
        .font(.system(size: max(style.inlineMathFontSize - 3, 11), design: .monospaced))
        .foregroundStyle(style.secondaryTextColor)
    }
  }

  @ViewBuilder
  private func displayBlock(_ latex: String) -> some View {
    if Math.canRender(latex) {
      // A horizontal scroller proposes zero width, which the typesetter treats as an
      // empty formula. Measure the natural width first, give the math exactly that
      // frame, and let the scroller handle formulas wider than the bubble.
      let naturalWidth = Math.naturalSize(for: latex, fontSize: style.displayMathFontSize).width
      ScrollView(.horizontal, showsIndicators: false) {
        Math(latex)
          .mathTypesettingStyle(.display)
          .mathFont(Math.Font(name: .latinModern, size: style.displayMathFontSize))
          .foregroundStyle(style.textColor)
          .frame(width: max(ceil(naturalWidth) + 16, 1), alignment: .leading)
          .padding(.vertical, 2)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityLabel(Text("Formula"))
    } else {
      Text(verbatim: latex)
        .font(.system(size: max(style.displayMathFontSize - 6, 11), design: .monospaced))
        .foregroundStyle(style.secondaryTextColor)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
  }

  // MARK: - Images

  @ViewBuilder
  private func imageBlock(alt: String, url urlString: String) -> some View {
    if let url = URL(string: urlString),
       let scheme = url.scheme?.lowercased(),
       scheme == "http" || scheme == "https" {
      AsyncImage(url: url) { phase in
        switch phase {
        case .success(let image):
          image
            .resizable()
            .scaledToFit()
        case .failure:
          Text(alt.isEmpty ? "Image unavailable" : alt)
            .font(.footnote)
            .foregroundStyle(style.secondaryTextColor)
        default:
          ProgressView()
            .controlSize(.small)
        }
      }
      .frame(maxWidth: style.maximumImageWidth, alignment: .leading)
      .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      .accessibilityLabel(Text(alt.isEmpty ? "Image" : alt))
    } else if !alt.isEmpty {
      Text(alt)
        .font(.footnote)
        .foregroundStyle(style.secondaryTextColor)
    }
  }

  // MARK: - Tables

  @ViewBuilder
  private func tableBlock(
    header: [Content],
    alignments: [MarkdownBlock.TableAlignment],
    rows: [[Content]]
  ) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
        GridRow {
          ForEach(Array(header.enumerated()), id: \.offset) { index, cell in
            tableCell(cell, index: index, alignments: alignments, isHeader: true)
          }
        }
        ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
          GridRow {
            ForEach(Array(row.enumerated()), id: \.offset) { index, cell in
              tableCell(cell, index: index, alignments: alignments, isHeader: false)
                .background(
                  rowIndex.isMultiple(of: 2)
                    ? Color.clear
                    : style.codeBackground.opacity(0.45)
                )
            }
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .stroke(style.codeBackground, lineWidth: 1)
      )
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityLabel(Text("Table"))
  }

  @ViewBuilder
  private func tableCell(
    _ content: Content,
    index: Int,
    alignments: [MarkdownBlock.TableAlignment],
    isHeader: Bool
  ) -> some View {
    let alignment = index < alignments.count ? alignments[index] : .leading
    Group {
      switch content {
      case .prose(let text):
        Text(MarkdownTextBuilder.attributed(text))
          .font(isHeader ? style.textFont.weight(.semibold) : style.textFont)
          .foregroundStyle(style.textColor)
      case .flow(let segments):
        InlineMathFlowLayout(horizontalSpacing: 3, verticalSpacing: 2) {
          ForEach(Array(flowItems(for: segments).enumerated()), id: \.offset) { _, item in
            switch item {
            case .word(let word):
              Text(word)
                .font(isHeader ? style.textFont.weight(.semibold) : style.textFont)
                .foregroundStyle(style.textColor)
                .fixedSize()
            case .math(let latex):
              mathItem(latex)
            case .lineBreak:
              Color.clear.frame(width: 0, height: 0).flowLineBreak()
            }
          }
        }
        .frame(maxWidth: style.tableCellMathWidth, alignment: frameAlignment(alignment))
      }
    }
    .multilineTextAlignment(textAlignment(alignment))
    .frame(minWidth: 48, alignment: frameAlignment(alignment))
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(isHeader ? style.codeBackground : Color.clear)
  }

  private func frameAlignment(_ alignment: MarkdownBlock.TableAlignment) -> Alignment {
    switch alignment {
    case .leading: return .leading
    case .center: return .center
    case .trailing: return .trailing
    }
  }

  private func textAlignment(_ alignment: MarkdownBlock.TableAlignment) -> TextAlignment {
    switch alignment {
    case .leading: return .leading
    case .center: return .center
    case .trailing: return .trailing
    }
  }

  // MARK: - Block construction

  private static func makeBlocks(from markdown: String, style: Style) -> [Block] {
    var output: [Block] = []
    for block in MarkdownBlockParser.parse(markdown) {
      switch block {
      case .code(let language, let code):
        output.append(.code(language: language, code: code))
      case .rule:
        output.append(.rule)
      case .heading(let level, let text):
        output.append(.heading(level: level, content: content(from: segments(from: text))))
      case .listItem(let marker, let indent, let text):
        output.append(.listItem(marker: marker, indent: indent, content: content(from: segments(from: text))))
      case .quote(let text):
        output.append(.quote(content(from: segments(from: text))))
      case .image(let alt, let url):
        output.append(.image(alt: alt, url: url))
      case .table(let header, let alignments, let rows):
        output.append(
          .table(
            header: header.map { content(from: segments(from: $0)) },
            alignments: alignments,
            rows: rows.map { row in row.map { content(from: segments(from: $0)) } }
          )
        )
      case .paragraph(let text):
        output.append(contentsOf: paragraphBlocks(from: text, style: style))
      }
    }
    return output
  }

  private static func segments(from text: String) -> [MarkdownSegment] {
    MathMarkdownParser.segments(from: text)
  }

  private static func content(from segments: [MarkdownSegment]) -> Content {
    let hasMath = segments.contains { segment in
      if case .text = segment { return false }
      return true
    }
    if hasMath {
      return .flow(segments)
    }
    var prose = ""
    for segment in segments {
      if case .text(let value) = segment { prose += value }
    }
    return .prose(prose)
  }

  /// Splits one Markdown paragraph into prose/flow blocks plus standalone display
  /// formulas. Inline formulas wider than the configured limit are promoted too: on a
  /// watch an overflowing inline formula has no way to scroll, which produced the
  /// clipped "blind" edges.
  private static func paragraphBlocks(from text: String, style: Style) -> [Block] {
    var output: [Block] = []
    var buffer: [MarkdownSegment] = []

    func flush() {
      guard !buffer.isEmpty else { return }
      output.append(.paragraph(content(from: buffer)))
      buffer.removeAll()
    }

    for segment in segments(from: text) {
      switch segment {
      case .displayMath(let latex):
        flush()
        output.append(.display(latex))
      case .inlineMath(let latex):
        let width = Math.naturalSize(for: latex, fontSize: style.inlineMathFontSize).width
        if width > style.maximumInlineMathWidth {
          flush()
          output.append(.display(latex))
        } else {
          buffer.append(segment)
        }
      case .text:
        buffer.append(segment)
      }
    }

    flush()
    return output
  }

  private func flowItems(for segments: [MarkdownSegment]) -> [FlowItem] {
    var items: [FlowItem] = []
    for segment in segments {
      switch segment {
      case .text(let text):
        for word in MarkdownTextBuilder.flowWords(text) {
          if String(word.characters) == "\n" {
            items.append(.lineBreak)
          } else {
            items.append(.word(word))
          }
        }
      case .inlineMath(let latex):
        items.append(.math(latex))
      case .displayMath(let latex):
        items.append(.math(latex))
      }
    }
    return items
  }

  // MARK: - Fonts

  private func headingFont(_ level: Int) -> Font {
    #if os(watchOS)
    switch level {
    case 1: return .headline
    case 2: return .headline
    default: return .subheadline.weight(.semibold)
    }
    #else
    switch level {
    case 1: return .title3.weight(.bold)
    case 2: return .headline
    default: return .subheadline.weight(.semibold)
    }
    #endif
  }
}

/// Environment action for previewing HTML / SVG / Mermaid code blocks on iOS.
public struct VektorArtifactPreviewAction: Sendable {
  private let handler: @MainActor (String, String) -> Void

  public init(_ handler: @escaping @MainActor (String, String) -> Void) {
    self.handler = handler
  }

  @MainActor
  public func callAsFunction(language: String, code: String) {
    handler(language, code)
  }
}

private struct VektorPreviewArtifactKey: EnvironmentKey {
  static let defaultValue: VektorArtifactPreviewAction? = nil
}

public extension EnvironmentValues {
  var vektorPreviewArtifact: VektorArtifactPreviewAction? {
    get { self[VektorPreviewArtifactKey.self] }
    set { self[VektorPreviewArtifactKey.self] = newValue }
  }
}

/// Code block with horizontal scroll, language badge, "Копировать", and "Предпросмотр" for HTML/SVG/Mermaid on iOS.
private struct MarkdownCodeBlockView: View {
  let language: String?
  let code: String
  let style: NativeMathMarkdownView.Style

  #if os(iOS)
  @Environment(\.vektorPreviewArtifact) private var previewArtifact
  @Environment(\.vektorAccent) private var accent
  @State private var copied = false

  private var previewableKind: String? {
    if let lang = language?.lowercased() {
      if lang == "html" || lang == "htm" { return "html" }
      if lang == "svg" { return "svg" }
      if lang == "mermaid" { return "mermaid" }
    }
    let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if trimmed.hasPrefix("<!doctype html") || trimmed.hasPrefix("<html") { return "html" }
    if trimmed.hasPrefix("<svg") { return "svg" }
    return nil
  }

  private var headerTitle: String {
    if let language, !language.isEmpty {
      return language.uppercased()
    }
    return "Код"
  }
  #endif

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      #if os(iOS)
      HStack(spacing: 12) {
        Text(headerTitle)
          .font(.caption2.weight(.semibold))
          .foregroundStyle(style.secondaryTextColor)
        Spacer(minLength: 0)
        if let kind = previewableKind, let previewArtifact {
          Button {
            previewArtifact(language: kind, code: code)
          } label: {
            Label("Предпросмотр", systemImage: "play.fill")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(accent)
          }
          .buttonStyle(.plain)
        }
        Button {
          UIPasteboard.general.string = code
          copied = true
          Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
          }
        } label: {
          Label(copied ? "Скопировано" : "Копировать", systemImage: copied ? "checkmark" : "doc.on.doc")
            .font(.caption2.weight(.medium))
            .foregroundStyle(copied ? VektorTheme.success : style.secondaryTextColor)
        }
        .buttonStyle(.plain)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(style.codeBackground.opacity(0.6))
      #endif

      ScrollView(.horizontal, showsIndicators: false) {
        Text(verbatim: code)
          .font(.system(.footnote, design: .monospaced))
          .foregroundStyle(style.textColor)
          .modifier(SelectableTextModifier(enabled: style.selectable))
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(style.codeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    .accessibilityLabel(Text("Блок кода"))
  }
}

/// `.textSelection` exists on iOS but not on watchOS; this keeps one call site.
private struct SelectableTextModifier: ViewModifier {
  let enabled: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    #if os(iOS)
    if enabled {
      content.textSelection(.enabled)
    } else {
      content
    }
    #else
    content
    #endif
  }
}
