import SwiftUI

/// Smooth 60fps `TimelineView`-driven AI thinking indicator supporting 10 selectable styles
/// across both iOS and watchOS, with full Reduce Motion support.
public struct StreamingIndicator: View {
  @Environment(\.vektorAccent) private var accent
  @Environment(\.vektorThinkingStyle) private var environmentStyle
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let label: String?
  private let overrideStyle: ThinkingAnimationStyle?

  public init(label: String? = nil, style: ThinkingAnimationStyle? = nil) {
    self.label = label
    self.overrideStyle = style
  }

  private var style: ThinkingAnimationStyle {
    overrideStyle ?? environmentStyle
  }

  public var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion)) { context in
      let t = reduceMotion ? 0.0 : context.date.timeIntervalSinceReferenceDate
      content(time: t)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(label ?? "Печатает ответ")
  }

  @ViewBuilder
  private func content(time t: Double) -> some View {
    HStack(spacing: 8) {
      switch style {
      case .claudeSpark:
        claudeSparkGlyph(t: t)
        if let label { shimmerLabel(label, t: t) }

      case .geminiOrb:
        geminiOrbGlyph(t: t)
        if let label { shimmerLabel(label, t: t) }

      case .smoothWave:
        smoothWaveGlyph(t: t)
        if let label { plainLabel(label) }

      case .searchOrbit:
        searchOrbitGlyph(t: t)
        if let label { plainLabel(label) }

      case .pulseCircle:
        pulseCircleGlyph(t: t)
        if let label { plainLabel(label) }

      case .equalizerBars:
        equalizerGlyph(t: t)
        if let label { plainLabel(label) }

      case .helixDots:
        helixGlyph(t: t)
        if let label { plainLabel(label) }

      case .neuralGrid:
        neuralGridGlyph(t: t)
        if let label { plainLabel(label) }

      case .shimmerText:
        shimmerLabel(label ?? "Думает…", t: t)

      case .pendulum:
        pendulumGlyph(t: t)
        if let label { plainLabel(label) }
      }
    }
  }

  // MARK: - 1. Claude Spark

  private func claudeSparkGlyph(t: Double) -> some View {
    let angle = (t * 72).truncatingRemainder(dividingBy: 360)
    let pulse = 0.88 + 0.16 * sin(t * 3.2)
    return Image(systemName: "sparkle")
      .font(.footnote.weight(.semibold))
      .foregroundStyle(accent)
      .rotationEffect(.degrees(angle))
      .scaleEffect(pulse)
      .frame(width: 18, height: 18)
  }

  // MARK: - 2. Gemini Aurora Orb

  private func geminiOrbGlyph(t: Double) -> some View {
    let angle = (t * 110).truncatingRemainder(dividingBy: 360)
    let pulse = 0.92 + 0.12 * sin(t * 2.8)
    return ZStack {
      Circle()
        .fill(
          AngularGradient(
            colors: [
              Color(hex: "4F7CFF"),
              Color(hex: "9B6BFF"),
              Color(hex: "22D3EE"),
              Color(hex: "F472B6"),
              Color(hex: "4F7CFF"),
            ],
            center: .center
          )
        )
        .rotationEffect(.degrees(angle))
        .frame(width: 16, height: 16)
        .blur(radius: 2.5)
        .opacity(0.65)

      Circle()
        .fill(
          AngularGradient(
            colors: [
              Color(hex: "4F7CFF"),
              Color(hex: "A855F7"),
              Color(hex: "38BDF8"),
              Color(hex: "4F7CFF"),
            ],
            center: .center
          )
        )
        .rotationEffect(.degrees(angle))
        .frame(width: 12, height: 12)
        .scaleEffect(pulse)
    }
    .frame(width: 18, height: 18)
  }

  // MARK: - 3. Smooth 60fps Wave

  private func smoothWaveGlyph(t: Double) -> some View {
    HStack(spacing: 4) {
      ForEach(0..<3, id: \.self) { i in
        let wave = sin(t * 5.2 - Double(i) * 0.85)
        Circle()
          .fill(accent)
          .frame(width: 5.5, height: 5.5)
          .offset(y: CGFloat(-wave * 3.2))
          .opacity(0.45 + 0.55 * (wave * 0.5 + 0.5))
      }
    }
    .frame(height: 16)
  }

  // MARK: - 4. Perplexity Orbit Ring

  private func searchOrbitGlyph(t: Double) -> some View {
    let angle = (t * 260).truncatingRemainder(dividingBy: 360)
    return Circle()
      .trim(from: 0.08, to: 0.78)
      .stroke(
        AngularGradient(
          colors: [accent.opacity(0.05), accent],
          center: .center
        ),
        style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
      )
      .frame(width: 15, height: 15)
      .rotationEffect(.degrees(angle))
      .frame(width: 18, height: 18)
  }

  // MARK: - 5. ChatGPT Breathing Pulse

  private func pulseCircleGlyph(t: Double) -> some View {
    let cycle = (t * 0.85).truncatingRemainder(dividingBy: 1.0)
    let coreScale = 0.84 + 0.20 * sin(t * 3.8)
    return ZStack {
      Circle()
        .stroke(accent.opacity(1.0 - cycle), lineWidth: 1.5)
        .frame(width: 10, height: 10)
        .scaleEffect(1.0 + CGFloat(cycle * 0.95))
      Circle()
        .fill(accent)
        .frame(width: 9, height: 9)
        .scaleEffect(coreScale)
    }
    .frame(width: 18, height: 18)
  }

  // MARK: - 6. Equalizer Bars

  private func equalizerGlyph(t: Double) -> some View {
    HStack(spacing: 2.5) {
      ForEach(0..<5, id: \.self) { i in
        let phase = sin(t * 6.0 + Double(i) * 0.95) * 0.5 + 0.5
        Capsule()
          .fill(accent)
          .frame(width: 2.5, height: 14)
          .scaleEffect(y: CGFloat(0.28 + phase * 0.72), anchor: .center)
          .opacity(0.55 + 0.45 * phase)
      }
    }
    .frame(height: 16)
  }

  // MARK: - 7. DNA Helix Dots

  private func helixGlyph(t: Double) -> some View {
    HStack(spacing: 3.5) {
      ForEach(0..<4, id: \.self) { i in
        let a = t * 4.6 + Double(i) * 0.9
        let y1 = sin(a) * 4.0
        let y2 = -y1
        let d1 = cos(a) * 0.5 + 0.5
        ZStack {
          Circle()
            .fill(accent)
            .frame(width: 4.5, height: 4.5)
            .scaleEffect(0.75 + 0.35 * d1)
            .opacity(0.35 + 0.65 * d1)
            .offset(y: CGFloat(y1))
          Circle()
            .fill(accent.opacity(0.6))
            .frame(width: 4.5, height: 4.5)
            .scaleEffect(0.75 + 0.35 * (1.0 - d1))
            .opacity(0.35 + 0.65 * (1.0 - d1))
            .offset(y: CGFloat(y2))
        }
        .frame(width: 5, height: 16)
      }
    }
  }

  // MARK: - 8. Neural 3x3 Grid

  private func neuralGridGlyph(t: Double) -> some View {
    VStack(spacing: 2.5) {
      ForEach(0..<3, id: \.self) { row in
        HStack(spacing: 2.5) {
          ForEach(0..<3, id: \.self) { col in
            let wave = sin(t * 5.0 - Double(row + col) * 0.75) * 0.5 + 0.5
            Circle()
              .fill(accent)
              .frame(width: 3.5, height: 3.5)
              .scaleEffect(0.7 + 0.45 * wave)
              .opacity(0.22 + 0.78 * wave)
          }
        }
      }
    }
    .frame(width: 18, height: 18)
  }

  // MARK: - 10. Pendulum

  private func pendulumGlyph(t: Double) -> some View {
    let x = sin(t * 4.2) * 9.0
    return ZStack {
      Capsule()
        .fill(accent.opacity(0.18))
        .frame(width: 26, height: 4)
      Circle()
        .fill(accent)
        .frame(width: 7, height: 7)
        .offset(x: CGFloat(x))
    }
    .frame(width: 28, height: 16)
  }

  // MARK: - Labels

  private func plainLabel(_ text: String) -> some View {
    Text(text)
      .font(VektorTypography.caption.weight(.medium))
      .foregroundStyle(VektorTheme.textSecondary)
  }

  private func shimmerLabel(_ text: String, t: Double) -> some View {
    let sweep = (t * 0.65).truncatingRemainder(dividingBy: 1.0)
    let start = CGFloat(sweep * 2.2 - 0.8)
    let end = start + 0.6
    return Text(text)
      .font(VektorTypography.caption.weight(.medium))
      .foregroundStyle(VektorTheme.textSecondary)
      .overlay {
        LinearGradient(
          colors: [.clear, accent.opacity(0.85), .clear],
          startPoint: UnitPoint(x: start, y: 0.5),
          endPoint: UnitPoint(x: end, y: 0.5)
        )
        .mask {
          Text(text)
            .font(VektorTypography.caption.weight(.medium))
        }
      }
  }
}
