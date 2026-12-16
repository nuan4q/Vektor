import SwiftUI

/// Minimalist capsule chip for model selectors, context counters, and compact metadata.
public struct VKChip: View {
  @Environment(\.colorScheme) private var colorScheme

  private let title: String
  private let systemImage: String?
  private let showChevron: Bool
  private let tint: Color?

  public init(
    _ title: String,
    systemImage: String? = nil,
    showChevron: Bool = false,
    tint: Color? = nil
  ) {
    self.title = title
    self.systemImage = systemImage
    self.showChevron = showChevron
    self.tint = tint
  }

  public var body: some View {
    HStack(spacing: 5) {
      if let systemImage {
        Image(systemName: systemImage)
          .font(.caption.weight(.medium))
          .foregroundStyle(tint ?? VektorTheme.textSecondary)
      }
      Text(title)
        .font(.footnote.weight(.medium))
        .foregroundStyle(tint ?? VektorTheme.textPrimary)
        .lineLimit(1)
      if showChevron {
        Image(systemName: "chevron.down")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(VektorTheme.textSecondary)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .background(VektorTheme.surfaceSecondary, in: Capsule())
    .overlay {
      if colorScheme == .dark {
        Capsule()
          .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
      }
    }
    .shadow(
      color: colorScheme == .dark ? .clear : Color.black.opacity(0.04),
      radius: 4,
      y: 1
    )
  }
}
