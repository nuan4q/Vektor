import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

public extension Color {
  /// Creates a `Color` from a 6-digit hex string such as `"D9622B"` or `"#D9622B"`.
  init(hex: String) {
    let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    var value: UInt64 = 0
    Scanner(string: cleaned).scanHexInt64(&value)
    let r = Double((value >> 16) & 0xFF) / 255.0
    let g = Double((value >> 8) & 0xFF) / 255.0
    let b = Double(value & 0xFF) / 255.0
    self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
  }

  /// Dynamic semantic color adapting between light and dark appearances on iOS,
  /// and resolving to the dark appearance on watchOS.
  static func adaptive(lightHex: String, darkHex: String) -> Color {
    #if os(iOS)
    return Color(uiColor: UIColor { traits in
      let hex = traits.userInterfaceStyle == .dark ? darkHex : lightHex
      return UIColor(hex: hex)
    })
    #else
    return Color(hex: darkHex)
    #endif
  }
}

#if os(iOS)
private extension UIColor {
  convenience init(hex: String) {
    let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    var value: UInt64 = 0
    Scanner(string: cleaned).scanHexInt64(&value)
    let r = CGFloat((value >> 16) & 0xFF) / 255.0
    let g = CGFloat((value >> 8) & 0xFF) / 255.0
    let b = CGFloat(value & 0xFF) / 255.0
    self.init(red: r, green: g, blue: b, alpha: 1.0)
  }
}
#endif

/// Selectable warm/editorial accent colors.
public enum VektorAccentPreset: String, CaseIterable, Identifiable, Codable, Sendable {
  case terracotta
  case olive
  case inkBlue
  case plum
  case graphite

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .terracotta: return "Терракота"
    case .olive: return "Олива"
    case .inkBlue: return "Чернила"
    case .plum: return "Слива"
    case .graphite: return "Графит"
    }
  }

  public var lightHex: String {
    switch self {
    case .terracotta: return "D9622B"
    case .olive: return "6B7F3A"
    case .inkBlue: return "2F5D8A"
    case .plum: return "7A3E5C"
    case .graphite: return "4A4744"
    }
  }

  public var darkHex: String {
    switch self {
    case .terracotta: return "E8743F"
    case .olive: return "89A34E"
    case .inkBlue: return "5389BC"
    case .plum: return "A65C80"
    case .graphite: return "9C968F"
    }
  }

  public var color: Color {
    Color.adaptive(lightHex: lightHex, darkHex: darkHex)
  }

  public static func from(rawValue: String) -> VektorAccentPreset {
    VektorAccentPreset(rawValue: rawValue) ?? .terracotta
  }
}
