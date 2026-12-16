import SwiftUI

/// Editorial Warm design tokens for Vektor (iOS 17.2+ & watchOS 10.2+).
/// Preserves the `VektorTheme` facade so all existing call sites compile seamlessly.
public enum VektorTheme {
  /// 8pt rhythm spacing scale (with 4pt tight step).
  public enum Spacing {
    public static let hairline: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 16
    public static let l: CGFloat = 24
    public static let xl: CGFloat = 32
    public static let xxl: CGFloat = 48

    // Facade aliases
    public static let tight: CGFloat = 4
    public static let small: CGFloat = 8
    public static let medium: CGFloat = 12
    public static let regular: CGFloat = 16
    public static let loose: CGFloat = 24
  }

  public enum Radius {
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24

    // Facade aliases
    public static let control: CGFloat = 12
    public static let bubble: CGFloat = 16
    public static let card: CGFloat = 16
  }

  /// Minimum hit target on both platforms.
  public static let minimumTapTarget: CGFloat = 44

  /// Maximum readable measure for editorial prose on wide iPhones and iPads.
  public static let readableWidth: CGFloat = 660

  // MARK: - Semantic Palette (Editorial Warm)

  public static var background: Color {
    #if os(watchOS)
    return Color.black
    #else
    return Color.adaptive(lightHex: "FAF8F5", darkHex: "141311")
    #endif
  }

  public static var surface: Color {
    #if os(watchOS)
    return Color(hex: "181715")
    #else
    return Color.adaptive(lightHex: "FFFFFF", darkHex: "1E1C1A")
    #endif
  }

  public static var surfaceSecondary: Color {
    #if os(watchOS)
    return Color(hex: "242220")
    #else
    return Color.adaptive(lightHex: "F1EDE7", darkHex: "262320")
    #endif
  }

  public static var textPrimary: Color {
    Color.adaptive(lightHex: "1A1817", darkHex: "F2EFEA")
  }

  public static var textSecondary: Color {
    Color.adaptive(lightHex: "6B655E", darkHex: "A39C93")
  }

  public static var accent: Color {
    VektorAccentPreset.terracotta.color
  }

  public static func accent(for preset: VektorAccentPreset) -> Color {
    preset.color
  }

  public static var separator: Color {
    #if os(watchOS)
    return Color.white.opacity(0.14)
    #else
    return Color.adaptive(lightHex: "E6E0D8", darkHex: "2F2B28")
    #endif
  }

  public static var danger: Color {
    Color.adaptive(lightHex: "C2410C", darkHex: "F97316")
  }

  public static var success: Color {
    Color.adaptive(lightHex: "2F7D4A", darkHex: "4ADE80")
  }

  // MARK: - Facade roles

  public static var userBubble: Color { surfaceSecondary }
  public static var assistantBubble: Color { surface }
  public static var userBubbleForeground: Color { textPrimary }
  public static var assistantBubbleForeground: Color { textPrimary }
  public static var composerBackground: Color { surface }
  public static var failureTint: Color { danger }
  public static var pendingTint: Color { textSecondary }

  public static var bubbleCornerRadius: CGFloat {
    #if os(watchOS)
    return Radius.m
    #else
    return Radius.l
    #endif
  }

  // MARK: - Motion

  public static func spring(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)
  }

  public static func snappySpring(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82)
  }

  public static func gentleSpring(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86)
  }

  public static func animation(reduceMotion: Bool, duration: Double = 0.25) -> Animation? {
    reduceMotion ? nil : .easeInOut(duration: duration)
  }
}

// MARK: - Environment Accent (Swift 5.9 compatible, no @Entry)

private struct VektorAccentKey: EnvironmentKey {
  static let defaultValue: Color = VektorTheme.accent
}

public extension EnvironmentValues {
  var vektorAccent: Color {
    get { self[VektorAccentKey.self] }
    set { self[VektorAccentKey.self] = newValue }
  }
}
