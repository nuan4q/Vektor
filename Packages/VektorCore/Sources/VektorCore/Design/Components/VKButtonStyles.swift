import SwiftUI

/// Solid warm-accent capsule CTA button with subtle tactile spring press.
public struct VKPrimaryCapsuleButtonStyle: ButtonStyle {
  @Environment(\.vektorAccent) private var accent
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.isEnabled) private var isEnabled

  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.subheadline.weight(.semibold))
      .foregroundStyle(.white)
      .padding(.horizontal, VektorTheme.Spacing.m)
      .frame(minHeight: VektorTheme.minimumTapTarget)
      .background(
        Capsule()
          .fill(isEnabled ? accent : VektorTheme.textSecondary.opacity(0.35))
      )
      .shadow(
        color: isEnabled ? accent.opacity(configuration.isPressed ? 0.12 : 0.22) : .clear,
        radius: configuration.isPressed ? 4 : 10,
        y: configuration.isPressed ? 2 : 4
      )
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1.0)
      .opacity(configuration.isPressed ? 0.92 : 1.0)
      .animation(VektorTheme.snappySpring(reduceMotion: reduceMotion), value: configuration.isPressed)
  }
}

/// Quiet secondary action button on `surfaceSecondary` with soft elevation (no harsh border).
public struct VKQuietButtonStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme

  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.subheadline.weight(.medium))
      .foregroundStyle(VektorTheme.textPrimary)
      .padding(.horizontal, VektorTheme.Spacing.m)
      .frame(minHeight: VektorTheme.minimumTapTarget)
      .background(
        Capsule()
          .fill(VektorTheme.surfaceSecondary)
      )
      .shadow(
        color: colorScheme == .dark ? .clear : Color.black.opacity(configuration.isPressed ? 0.02 : 0.05),
        radius: configuration.isPressed ? 2 : 6,
        y: configuration.isPressed ? 1 : 2
      )
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1.0)
      .animation(VektorTheme.snappySpring(reduceMotion: reduceMotion), value: configuration.isPressed)
  }
}

// MARK: - Static Member Lookup

public extension ButtonStyle where Self == VKPrimaryCapsuleButtonStyle {
  static var vkPrimary: VKPrimaryCapsuleButtonStyle { .init() }
}

public extension ButtonStyle where Self == VKQuietButtonStyle {
  static var vkQuiet: VKQuietButtonStyle { .init() }
}

// MARK: - Soft Elevated Surface Modifier

/// Applies Editorial Warm soft surface elevation:
/// - Light mode: subtle ambient shadow (no harsh border).
/// - Dark mode: gentle tonal highlight ring (since shadows disappear on dark surfaces).
public struct VKElevatedSurfaceModifier: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme

  let cornerRadius: CGFloat
  let fill: Color
  let shadowRadius: CGFloat
  let shadowY: CGFloat

  public init(
    cornerRadius: CGFloat = VektorTheme.Radius.l,
    fill: Color = VektorTheme.surface,
    shadowRadius: CGFloat = 12,
    shadowY: CGFloat = 4
  ) {
    self.cornerRadius = cornerRadius
    self.fill = fill
    self.shadowRadius = shadowRadius
    self.shadowY = shadowY
  }

  public func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    content
      .background(fill, in: shape)
      .overlay {
        if colorScheme == .dark {
          shape
            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        }
      }
      .compositingGroup()
      .shadow(
        color: colorScheme == .dark ? Color.black.opacity(0.32) : Color.black.opacity(0.06),
        radius: shadowRadius,
        y: shadowY
      )
  }
}

public extension View {
  func vkElevatedSurface(
    cornerRadius: CGFloat = VektorTheme.Radius.l,
    fill: Color = VektorTheme.surface,
    shadowRadius: CGFloat = 12,
    shadowY: CGFloat = 4
  ) -> some View {
    modifier(
      VKElevatedSurfaceModifier(
        cornerRadius: cornerRadius,
        fill: fill,
        shadowRadius: shadowRadius,
        shadowY: shadowY
      )
    )
  }
}
