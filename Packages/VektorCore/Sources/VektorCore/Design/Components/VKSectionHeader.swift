import SwiftUI

/// Minimalist editorial section header with subtle uppercase tracking.
public struct VKSectionHeader: View {
  private let title: String

  public init(_ title: String) {
    self.title = title
  }

  public var body: some View {
    Text(title)
      .font(.caption.weight(.semibold))
      .foregroundStyle(VektorTheme.textSecondary)
      .textCase(.uppercase)
      .tracking(0.8)
  }
}
