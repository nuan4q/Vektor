import SwiftUI
import SwiftData
import VektorCore

@main
struct VektorApp: App {
  @StateObject private var app: AppModel
  private let container: ModelContainer

  init() {
    let schema = Schema([ConversationRecord.self, MessageRecord.self])
    let resolvedContainer: ModelContainer
    let unavailable: Bool
    do {
      resolvedContainer = try ModelContainer(for: schema)
      unavailable = false
    } catch {
      VLog.error("Persistent store unavailable, falling back to memory: \(error.localizedDescription)")
      let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
      do {
        resolvedContainer = try ModelContainer(for: schema, configurations: configuration)
        unavailable = true
      } catch {
        fatalError("Unable to initialize even in-memory ModelContainer: \(error.localizedDescription)")
      }
    }
    self.container = resolvedContainer
    _app = StateObject(
      wrappedValue: AppModel(
        modelContext: resolvedContainer.mainContext,
        storageUnavailable: unavailable
      )
    )
  }

  var body: some Scene {
    WindowGroup {
      RootView(settings: app.settings)
        .environmentObject(app)
        .environmentObject(app.settings)
        .modelContainer(container)
        .gatesExternalLinks()
    }
  }
}

struct RootView: View {
  @EnvironmentObject private var app: AppModel
  @ObservedObject var settings: SettingsStore

  private var accent: Color {
    VektorAccentPreset.from(rawValue: settings.accentPresetRaw).color
  }

  var body: some View {
    VStack(spacing: 0) {
      if app.storageUnavailable {
        HStack(spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
          Text("Хранилище недоступно, данные не сохранятся")
            .font(.footnote.weight(.medium))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(VektorTheme.danger)
      }

      ConversationListView()
    }
    .tint(accent)
    .environment(\.vektorAccent, accent)
    .environment(\.vektorThinkingStyle, settings.thinkingStyle)
    .preferredColorScheme(settings.themeMode.colorScheme)
    .task {
      await UpdateReminder.shared.activate()
    }
  }
}
