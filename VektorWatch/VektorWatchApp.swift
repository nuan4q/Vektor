import SwiftUI
import VektorCore

@main
struct VektorWatchApp: App {
  @StateObject private var app = WatchAppModel()

  var body: some Scene {
    WindowGroup {
      WatchRootView()
        .environmentObject(app)
        .environmentObject(app.store)
    }
  }
}

private struct WatchRootView: View {
  @EnvironmentObject private var store: WatchStore

  private var accent: Color {
    VektorAccentPreset.from(rawValue: store.preferences.accentPresetRaw).color
  }

  var body: some View {
    WatchConversationListView()
      .tint(accent)
      .environment(\.vektorAccent, accent)
      .environment(\.vektorThinkingStyle, ThinkingAnimationStyle.from(rawValue: store.preferences.thinkingStyleRaw))
  }
}

/// Watch-side object graph: one store, one sync service, one ordered event consumer.
@MainActor
final class WatchAppModel: ObservableObject {
  let store: WatchStore
  let sync: WatchSyncService
  @Published private(set) var reachable = false

  private var syncLoopTask: Task<Void, Never>?

  init() {
    let store = WatchStore()
    let sync = WatchSyncService()
    self.store = store
    self.sync = sync
    store.sync = sync
    store.activate()

    syncLoopTask = Task { @MainActor [weak self] in
      guard let self else { return }
      for await event in self.sync.events {
        switch event {
        case .reachability(let value):
          self.reachable = value
        case .received(let envelope):
          self.store.apply(envelope)
        }
      }
    }
  }
}