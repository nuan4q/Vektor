import SwiftUI
import VektorCore

/// Renders one of Vektor's 10 GPU-accelerated Metal background shaders behind the chat
/// (with automatic light/dark adaptation, Reduce Motion support, and subtle boost while streaming).
struct ChatShaderBackgroundView: View {
  let shader: ChatBackgroundShader
  var isActive: Bool = false

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if let functionName = shader.metalFunctionName {
      TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
        let time = reduceMotion ? 2.5 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
        let isDark: Float = colorScheme == .dark ? 1.0 : 0.0
        let intensity: Float = isActive ? 0.85 : 0.58

        Rectangle()
          .fill(VektorTheme.background)
          .visualEffect { content, proxy in
            content.colorEffect(
              Shader(
                function: ShaderFunction(library: .default, name: functionName),
                arguments: [
                  .float(Float(time)),
                  .float2(proxy.size),
                  .float(isDark),
                  .float(intensity),
                ]
              )
            )
          }
      }
      .ignoresSafeArea()
    } else {
      VektorTheme.background
        .ignoresSafeArea()
    }
  }
}
