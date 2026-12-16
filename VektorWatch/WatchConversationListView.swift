import SwiftUI
import VektorCore

/// Minimalist Editorial Warm watch home: clean OLED surfaces, synced accent color,
/// prominent "Новый чат" capsule, serif rows, and compact sync status footer.
struct WatchConversationListView: View {
  private enum Route: Hashable {
    case conversation(UUID, autoCompose: Bool)
  }

  @EnvironmentObject private var app: WatchAppModel
  @EnvironmentObject private var store: WatchStore
  @Environment(\.vektorAccent) private var accent
  @State private var path: [Route] = []
  @State private var showsSettings = false
  @State private var showsCall = false
  @State private var callConversationID = UUID()

  var body: some View {
    NavigationStack(path: $path) {
      List {
        Section {
          Button(action: startConversation) {
            HStack(spacing: 6) {
              Image(systemName: "square.and.pencil")
                .font(.footnote.weight(.semibold))
              Text("Новый чат")
                .font(.footnote.weight(.semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(accent, in: Capsule())
          }
          .buttonStyle(.plain)
          .listRowBackground(Color.clear)
          .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
        }

        if store.conversations.isEmpty {
          Section {
            VStack(alignment: .leading, spacing: 4) {
              Text("Нет чатов")
                .font(.system(.headline, design: .serif).weight(.semibold))
                .foregroundStyle(VektorTheme.textPrimary)
              Text("Нажмите «Новый чат», чтобы спросить голосом или текстом.")
                .font(.footnote)
                .foregroundStyle(VektorTheme.textSecondary)
            }
            .padding(.vertical, 6)
          }
          .listRowBackground(VektorTheme.surface)
        } else {
          Section {
            ForEach(store.conversations) { conversation in
              NavigationLink(value: Route.conversation(conversation.id, autoCompose: false)) {
                WatchConversationRow(
                  title: conversation.title,
                  preview: conversation.lastAssistantText,
                  updatedAt: conversation.updatedAt
                )
              }
              .listRowBackground(VektorTheme.surface)
              .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                  store.deleteConversation(conversation.id)
                } label: {
                  Label("Удалить", systemImage: "trash")
                }
              }
            }
          }
        }

        Section {
          syncStatusRow
        }
        .listRowBackground(Color.clear)
      }
      .navigationTitle("Vektor")
      .navigationDestination(for: Route.self) { route in
        switch route {
        case .conversation(let identifier, let autoCompose):
          WatchConversationThreadView(
            conversationID: identifier,
            opensComposerOnAppear: autoCompose
          )
        }
      }
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            showsSettings = true
          } label: {
            Image(systemName: "gearshape.fill")
              .font(.system(size: 16, weight: .semibold))
              .foregroundStyle(.white)
          }
          .accessibilityLabel("Настройки")
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            callConversationID = UUID()
            showsCall = true
          } label: {
            Image(systemName: "phone.fill")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.white)
          }
          .accessibilityLabel("Позвонить ИИ")
        }
      }
      .fullScreenCover(isPresented: $showsCall) {
        WatchCallView(store: store, conversationID: callConversationID)
          .environmentObject(store)
          .tint(accent)
          .environment(\.vektorAccent, accent)
      }
      .sheet(isPresented: $showsSettings) {
        WatchSettingsView()
          .environmentObject(app)
          .environmentObject(store)
          .tint(accent)
          .environment(\.vektorAccent, accent)
      }
      .containerBackground(for: .navigation) { Color.black }
    }
    .onOpenURL { url in
      guard url.scheme == "vektor" else { return }
      if url.host == "new" {
        path = [.conversation(UUID(), autoCompose: true)]
      }
    }
  }

  private var syncStatusRow: some View {
    HStack(spacing: 6) {
      Circle()
        .fill(app.reachable ? VektorTheme.success : VektorTheme.textSecondary.opacity(0.5))
        .frame(width: 6, height: 6)
      if let synced = store.lastSyncedAt {
        Text("iPhone · \(synced.formatted(date: .omitted, time: .shortened))")
          .font(.caption2)
          .foregroundStyle(VektorTheme.textSecondary)
      } else {
        Text(app.reachable ? "iPhone рядом" : "Офлайн")
          .font(.caption2)
          .foregroundStyle(VektorTheme.textSecondary)
      }
    }
  }

  private func startConversation() {
    path.append(.conversation(UUID(), autoCompose: false))
  }
}

private struct WatchConversationRow: View {
  let title: String
  let preview: String?
  let updatedAt: Date

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        Text(title)
          .font(.system(.subheadline, design: .serif).weight(.semibold))
          .foregroundStyle(VektorTheme.textPrimary)
          .lineLimit(1)
        Spacer(minLength: 4)
        Text(updatedAt, format: .relative(presentation: .named))
          .font(.caption2.monospacedDigit())
          .foregroundStyle(VektorTheme.textSecondary)
      }
      if let preview, !preview.isEmpty {
        Text(preview.replacingOccurrences(of: "\n", with: " "))
          .font(.caption2)
          .foregroundStyle(VektorTheme.textSecondary)
          .lineLimit(2)
      }
    }
  }
}