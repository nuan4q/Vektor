import SwiftUI

/// Editorial Warm typography scale. Every style uses system dynamic text styles so
/// Dynamic Type scales naturally across all accessibility sizes.
public enum VektorTypography {
  public static let displayLarge: Font = .system(.largeTitle, design: .serif).weight(.bold)
  public static let display: Font = .system(.title, design: .serif).weight(.bold)
  public static let editorialTitle: Font = .system(.title2, design: .serif).weight(.semibold)
  public static let rowTitle: Font = .system(.headline, design: .serif).weight(.semibold)
  public static let heading: Font = .system(.title3, design: .default).weight(.semibold)
  public static let body: Font = .body
  public static let bodySerif: Font = .system(.body, design: .serif)
  public static let callout: Font = .callout
  public static let caption: Font = .footnote
  public static let micro: Font = .caption2
  public static let mono: Font = .system(.caption, design: .monospaced)
}
