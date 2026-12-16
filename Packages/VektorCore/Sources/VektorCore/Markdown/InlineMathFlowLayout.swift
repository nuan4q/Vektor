import SwiftUI

/// Flows words and inline formulas as one wrapped paragraph.
///
/// A plain `HStack` cannot do this: text must wrap, formulas must keep their own size
/// and baseline, and both must share the paragraph's line box. The layout measures
/// every subview once, packs them into lines, and centers each item vertically inside
/// its line so a fraction does not sit on the baseline of the surrounding words.
public struct InlineMathFlowLayout: Layout {
  public var horizontalSpacing: CGFloat
  public var verticalSpacing: CGFloat

  public init(horizontalSpacing: CGFloat = 4, verticalSpacing: CGFloat = 6) {
    self.horizontalSpacing = horizontalSpacing
    self.verticalSpacing = verticalSpacing
  }

  private struct Placement {
    var index: Int
    var size: CGSize
  }

  private struct Line {
    var placements: [Placement] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  private func computedLines(subviews: Subviews, maxWidth: CGFloat) -> [Line] {
    var lines: [Line] = []
    var current = Line()

    for index in subviews.indices {
      if subviews[index][FlowLineBreakKey.self] {
        if !current.placements.isEmpty {
          lines.append(current)
          current = Line()
        }
        continue
      }
      let size = subviews[index].sizeThatFits(.unspecified)
      if current.placements.isEmpty {
        current = Line(placements: [Placement(index: index, size: size)], width: size.width, height: size.height)
        continue
      }
      let candidateWidth = current.width + horizontalSpacing + size.width
      if maxWidth.isFinite, candidateWidth > maxWidth {
        lines.append(current)
        current = Line(placements: [Placement(index: index, size: size)], width: size.width, height: size.height)
      } else {
        current.placements.append(Placement(index: index, size: size))
        current.width = candidateWidth
        current.height = max(current.height, size.height)
      }
    }

    if !current.placements.isEmpty {
      lines.append(current)
    }
    return lines
  }

  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    let maxWidth = proposal.width ?? .infinity
    let lines = computedLines(subviews: subviews, maxWidth: maxWidth)
    guard !lines.isEmpty else { return .zero }
    let width = lines.map(\.width).max() ?? 0
    let height = lines.reduce(0) { $0 + $1.height } + verticalSpacing * CGFloat(lines.count - 1)
    return CGSize(width: min(width, maxWidth.isFinite ? maxWidth : width), height: height)
  }

  public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    let lines = computedLines(subviews: subviews, maxWidth: bounds.width)
    var y = bounds.minY
    for line in lines {
      var x = bounds.minX
      for placement in line.placements {
        let itemHeight = placement.size.height
        let centerY = y + (line.height - itemHeight) / 2 + itemHeight / 2
        subviews[placement.index].place(
          at: CGPoint(x: x + placement.size.width / 2, y: centerY),
          anchor: .center,
          proposal: ProposedViewSize(placement.size)
        )
        x += placement.size.width + horizontalSpacing
      }
      y += line.height + verticalSpacing
    }
  }
}

/// Marks a zero-sized flow item that forces the next word onto a new line.
struct FlowLineBreakKey: LayoutValueKey {
  static let defaultValue = false
}

extension View {
  func flowLineBreak() -> some View {
    layoutValue(key: FlowLineBreakKey.self, value: true)
  }
}
