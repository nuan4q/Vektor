import Foundation
import SwiftUI

// Vektor addition (not upstream): lets the chat renderer detect formulas the parser
// cannot type-set, so it can show the source instead of an empty box.
private final class MathSizeBox: NSObject {
  let size: CGSize

  init(_ size: CGSize) {
    self.size = size
  }
}

private enum MathNaturalSizeCache {
  static let shared: NSCache<NSString, MathSizeBox> = {
    let cache = NSCache<NSString, MathSizeBox>()
    cache.countLimit = 250
    return cache
  }()
}

private enum MathRenderableCache {
  static let shared: NSCache<NSString, NSNumber> = {
    let cache = NSCache<NSString, NSNumber>()
    cache.countLimit = 250
    return cache
  }()
}

extension Math {
  /// Whether `latex` parses and produces a display tree.
  public static func canRender(_ latex: String) -> Bool {
    let key = latex as NSString
    if let cached = MathRenderableCache.shared.object(forKey: key) {
      return cached.boolValue
    }
    let renderable = DisplayProvider.shared.display(
      for: latex,
      font: Math.Font(name: .latinModern, size: 20),
      style: .display,
      proposedWidth: 0
    ) != nil
    MathRenderableCache.shared.setObject(NSNumber(value: renderable), forKey: key)
    return renderable
  }
}

extension Math {
  /// Natural size of a display formula, ignoring the surrounding width.
  ///
  /// Used to size horizontal scrollers: the SwiftUI view gives a wide formula its
  /// intrinsic width instead of the scroller's zero proposal.
  public static func naturalSize(for latex: String, fontSize: CGFloat) -> CGSize {
    let key = "\(latex)|\(fontSize)" as NSString
    if let cached = MathNaturalSizeCache.shared.object(forKey: key) {
      return cached.size
    }
    let bounds = typographicBounds(
      for: latex,
      fitting: ProposedViewSize(width: 100_000, height: nil),
      font: Math.Font(name: .latinModern, size: fontSize),
      style: .display
    )
    MathNaturalSizeCache.shared.setObject(MathSizeBox(bounds.size), forKey: key)
    return bounds.size
  }
}
