import SwiftUI
import VektorCore
import WebKit

struct ArtifactPreviewPayload: Identifiable {
  let id = UUID()
  let language: String
  let code: String
}

/// Interactive sandboxed WKWebView preview for HTML, SVG, and Mermaid code blocks.
struct ArtifactPreviewSheet: View {
  let payload: ArtifactPreviewPayload

  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @State private var reloadTick = 0

  private var title: String {
    switch payload.language.lowercased() {
    case "svg": return "Предпросмотр SVG"
    case "mermaid": return "Диаграмма Mermaid"
    default: return "Предпросмотр HTML"
    }
  }

  var body: some View {
    NavigationStack {
      ArtifactWebView(
        html: wrappedHTML,
        reloadTick: reloadTick
      )
      .ignoresSafeArea(edges: .bottom)
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            reloadTick += 1
          } label: {
            Image(systemName: "arrow.clockwise")
          }
          .accessibilityLabel("Обновить")
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Готово") { dismiss() }
        }
      }
    }
  }

  private var wrappedHTML: String {
    let bg = colorScheme == .dark ? "#141311" : "#FAF8F5"
    let fg = colorScheme == .dark ? "#F2EFEA" : "#1A1817"
    let kind = payload.language.lowercased()

    if kind == "html" || kind == "htm" {
      let lower = payload.code.lowercased()
      if lower.contains("<html") || lower.contains("<!doctype") {
        return payload.code
      }
      return """
      <!doctype html>
      <html>
      <head>
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
          body { margin: 16px; background: \(bg); color: \(fg); font-family: -apple-system, sans-serif; }
        </style>
      </head>
      <body>\(payload.code)</body>
      </html>
      """
    }

    if kind == "svg" {
      return """
      <!doctype html>
      <html>
      <head>
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
          html, body { margin: 0; padding: 16px; min-height: 100vh; display: flex; align-items: center; justify-content: center; background: \(bg); color: \(fg); box-sizing: border-box; }
          svg { max-width: 100%; height: auto; }
        </style>
      </head>
      <body>\(payload.code)</body>
      </html>
      """
    }

    // Mermaid diagram rendered cleanly via mermaid.js with plain-text fallback if offline.
    let escaped = payload.code
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
    let mermaidTheme = colorScheme == .dark ? "dark" : "neutral"
    return """
    <!doctype html>
    <html>
    <head>
      <meta name="viewport" content="width=device-width, initial-scale=1.0">
      <style>
        body { margin: 16px; background: \(bg); color: \(fg); font-family: -apple-system, sans-serif; }
        .mermaid { display: flex; justify-content: center; }
        pre { white-space: pre-wrap; font-family: ui-monospace, monospace; font-size: 13px; }
      </style>
      <script src="https://cdn.jsdelivr.net/npm/mermaid@10/dist/mermaid.min.js"></script>
    </head>
    <body>
      <div class="mermaid">\(escaped)</div>
      <script>
        if (window.mermaid) {
          mermaid.initialize({ startOnLoad: true, theme: '\(mermaidTheme)' });
        }
      </script>
    </body>
    </html>
    """
  }
}

private struct ArtifactWebView: UIViewRepresentable {
  let html: String
  let reloadTick: Int

  func makeUIView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    let webView = WKWebView(frame: .zero, configuration: config)
    webView.isOpaque = false
    webView.backgroundColor = .clear
    webView.scrollView.backgroundColor = .clear
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {
    if context.coordinator.lastHTML != html || context.coordinator.lastTick != reloadTick {
      context.coordinator.lastHTML = html
      context.coordinator.lastTick = reloadTick
      webView.loadHTMLString(html, baseURL: nil)
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator {
    var lastHTML: String = ""
    var lastTick: Int = -1
  }
}
