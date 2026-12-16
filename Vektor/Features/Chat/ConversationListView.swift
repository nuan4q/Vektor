import SwiftData
import SwiftUI
import VektorCore

/// Editorial Warm home screen: grouped conversations, search, pinning, rename, Markdown export,
/// and direct navigation to Settings (no TabView).
struct ConversationListView: View {
  enum Route: Hashable {
    case existingChat(UUID)
    case newChat(UUID)
    case newChatWithDraft(UUID, String)
    case incognitoChat(UUID)
    case settings
  }

  private enum DateGroup: String, CaseIterable, Identifiable {
    case pinned = "Закреплённые"
    case today = "Сегодня"
    case yesterday = "Вчера"
    case thisWeek = "На этой неделе"
    case earlier = "Ранее"

    var id: String { rawValue }
  }

  @Environment(\.modelContext) private var context
  @Environment(\.vektorAccent) private var accent
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var settings: SettingsStore
  @ObservedObject private var shareBridge = VektorShareBridge.shared
  @Query(sort: \ConversationRecord.updatedAt, order: .reverse) private var conversations: [ConversationRecord]

  @State private var path: [Route] = []
  @State private var searchText: String = ""
  @State private var renamingConversation: ConversationRecord?
  @State private var renameDraft: String = ""
  @State private var pendingDeleteConversation: ConversationRecord?
  @State private var sharePayload: SharePayload?

  private var filteredConversations: [ConversationRecord] {
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !query.isEmpty else { return conversations }
    return conversations.filter { conv in
      if conv.title.lowercased().contains(query) { return true }
      return conv.messages.contains { $0.text.lowercased().contains(query) }
    }
  }

  private var groupedSections: [(DateGroup, [ConversationRecord])] {
    let calendar = Calendar.current
    let now = Date()
    let weekAgo = calendar.date(byAdding: .day, value: -7, to: now) ?? now

    var buckets: [DateGroup: [ConversationRecord]] = [:]
    for conv in filteredConversations {
      let group: DateGroup
      if conv.isPinned {
        group = .pinned
      } else if calendar.isDateInToday(conv.updatedAt) {
        group = .today
      } else if calendar.isDateInYesterday(conv.updatedAt) {
        group = .yesterday
      } else if conv.updatedAt >= weekAgo {
        group = .thisWeek
      } else {
        group = .earlier
      }
      buckets[group, default: []].append(conv)
    }

    return DateGroup.allCases.compactMap { group in
      guard let items = buckets[group], !items.isEmpty else { return nil }
      return (group, items)
    }
  }

  var body: some View {
    NavigationStack(path: $path) {
      List {
        ForEach(groupedSections, id: \.0.id) { group, items in
          Section {
            ForEach(items) { conversation in
              NavigationLink(value: Route.existingChat(conversation.id)) {
                ConversationRow(
                  title: conversation.title,
                  preview: previewText(for: conversation),
                  updatedAt: conversation.updatedAt,
                  isPinned: conversation.isPinned,
                  isCompact: settings.layoutDensity == .compact
                )
              }
              .listRowBackground(VektorTheme.background)
              .listRowSeparatorTint(VektorTheme.separator.opacity(0.65))
              .swipeActions(edge: .trailing, allowsFullSwipe: !settings.confirmDelete) {
                Button(role: .destructive) {
                  requestDelete(conversation)
                } label: {
                  Label("Удалить", systemImage: "trash")
                }
              }
              .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                  togglePin(conversation)
                } label: {
                  Label(conversation.isPinned ? "Открепить" : "Закрепить", systemImage: conversation.isPinned ? "pin.slash" : "pin")
                }
                .tint(accent)
              }
              .contextMenu {
                Button {
                  togglePin(conversation)
                } label: {
                  Label(conversation.isPinned ? "Открепить" : "Закрепить", systemImage: conversation.isPinned ? "pin.slash" : "pin")
                }
                Button {
                  renamingConversation = conversation
                  renameDraft = conversation.title
                } label: {
                  Label("Переименовать", systemImage: "pencil")
                }
                Button {
                  let markdown = ChatRepository(context: context).exportMarkdown(of: conversation)
                  sharePayload = SharePayload(title: conversation.title, text: markdown)
                } label: {
                  Label("Поделиться (Markdown)", systemImage: "square.and.arrow.up")
                }
                Divider()
                Button(role: .destructive) {
                  requestDelete(conversation)
                } label: {
                  Label("Удалить", systemImage: "trash")
                }
              }
            }
          } header: {
            VKSectionHeader(group.rawValue)
              .padding(.top, VektorTheme.Spacing.xs)
          }
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(VektorTheme.background)
      .searchable(text: $searchText, prompt: "Поиск по чатам")
      .navigationTitle("Vektor")
      .navigationBarTitleDisplayMode(.large)
      .navigationDestination(for: Route.self) { route in
        switch route {
        case .existingChat(let id):
          ChatScreenContainer(conversationID: id, onOpenBranch: { branchID in
            path.append(.existingChat(branchID))
          })
        case .newChat(let draftID):
          ChatScreenContainer(conversationID: nil, onOpenBranch: { branchID in
            path.append(.existingChat(branchID))
          })
          .id(draftID)
        case .newChatWithDraft(let draftID, let text):
          ChatScreenContainer(conversationID: nil, initialDraft: text, onOpenBranch: { branchID in
            path.append(.existingChat(branchID))
          })
          .id(draftID)
        case .incognitoChat(let draftID):
          ChatScreenContainer(conversationID: nil, isIncognito: true)
            .id(draftID)
        case .settings:
          SettingsScreen()
        }
      }
      .overlay {
        if conversations.isEmpty {
          ConversationEmptyStateView(onStartChat: startNewChat)
        } else if filteredConversations.isEmpty {
          ContentUnavailableView.search(text: searchText)
        }
      }
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button {
            path.append(.settings)
          } label: {
            Image(systemName: "gearshape")
              .font(.body.weight(.medium))
              .foregroundStyle(VektorTheme.textPrimary)
              .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
              .contentShape(Rectangle())
          }
          .accessibilityLabel("Настройки")
        }
        ToolbarItem(placement: .primaryAction) {
          HStack(spacing: 2) {
            Button(action: startIncognitoChat) {
              Image(systemName: "eye.slash")
                .font(.body.weight(.medium))
                .foregroundStyle(VektorTheme.textSecondary)
                .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Временный чат (инкогнито)")

            Button(action: startNewChat) {
              Image(systemName: "square.and.pencil")
                .font(.body.weight(.semibold))
                .foregroundStyle(accent)
                .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Новый чат")
          }
        }
      }
      .sheet(item: $sharePayload) { payload in
        ActivityShareSheet(payload: payload)
          .presentationDetents([.medium, .large])
      }
      .alert(
        "Переименовать чат",
        isPresented: Binding(
          get: { renamingConversation != nil },
          set: { if !$0 { renamingConversation = nil } }
        ),
        presenting: renamingConversation
      ) { conv in
        TextField("Название", text: $renameDraft)
        Button("Сохранить") {
          ChatRepository(context: context).rename(conv, title: renameDraft)
          app.shareIndex()
          renamingConversation = nil
        }
        Button("Отмена", role: .cancel) { renamingConversation = nil }
      }
      .confirmationDialog(
        "Удалить чат?",
        isPresented: Binding(
          get: { pendingDeleteConversation != nil },
          set: { if !$0 { pendingDeleteConversation = nil } }
        ),
        titleVisibility: .visible,
        presenting: pendingDeleteConversation
      ) { conv in
        Button("Удалить", role: .destructive) {
          performDelete(conv)
          pendingDeleteConversation = nil
        }
        Button("Отмена", role: .cancel) { pendingDeleteConversation = nil }
      } message: { _ in
        Text("Чат будет удалён с iPhone и Apple Watch.")
      }
      .onAppear {
        app.shareIndex()
        consumePendingShareIfAny()
      }
      .onChange(of: shareBridge.pendingDraft) { _, _ in
        consumePendingShareIfAny()
      }
      .onOpenURL { url in
        handleIncomingURL(url)
      }
      .onChange(of: app.watchReachable) { _, reachable in
        if reachable {
          app.shareIndex()
        }
      }
      .refreshable {
        app.shareIndex()
      }
    }
  }

  private func previewText(for conversation: ConversationRecord) -> String {
    let lastMsg = conversation.messages
      .filter { $0.roleRaw != ChatRole.system.rawValue }
      .max(by: { $0.createdAt < $1.createdAt })
    return (lastMsg?.text ?? "").replacingOccurrences(of: "\n", with: " ")
  }

  private func startNewChat() {
    // Lazy creation: no empty ConversationRecord is persisted until the user sends the first message.
    path.append(.newChat(UUID()))
  }

  private func startIncognitoChat() {
    path.append(.incognitoChat(UUID()))
  }

  private func consumePendingShareIfAny() {
    guard let draft = shareBridge.consume() else { return }
    path = [.newChatWithDraft(UUID(), draft)]
  }

  private func handleIncomingURL(_ url: URL) {
    guard url.scheme?.lowercased() == "vektor" else { return }
    let host = url.host?.lowercased() ?? ""
    if host == "share" {
      let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
      let text = comps?.queryItems?.first(where: { $0.name == "text" || $0.name == "q" })?.value ?? ""
      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        path = [.newChatWithDraft(UUID(), text)]
      } else {
        path = [.newChat(UUID())]
      }
    } else if host == "new" {
      path = [.newChat(UUID())]
    } else if host == "incognito" {
      path = [.incognitoChat(UUID())]
    }
  }

  private func togglePin(_ conversation: ConversationRecord) {
    ChatRepository(context: context).togglePin(conversation)
  }

  private func requestDelete(_ conversation: ConversationRecord) {
    if settings.confirmDelete {
      pendingDeleteConversation = conversation
    } else {
      performDelete(conversation)
    }
  }

  private func performDelete(_ conversation: ConversationRecord) {
    let id = conversation.id
    let repository = ChatRepository(context: context)
    repository.delete(conversation)
    app.shareDeletedConversation(id)
    app.shareIndex(repository.summaries())
  }
}

// MARK: - Extracted Subviews

private struct ConversationRow: View {
  let title: String
  let preview: String
  let updatedAt: Date
  let isPinned: Bool
  let isCompact: Bool

  @Environment(\.vektorAccent) private var accent

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        if isPinned {
          Image(systemName: "pin.fill")
            .font(.caption2)
            .foregroundStyle(accent)
        }
        Text(title)
          .font(VektorTypography.rowTitle)
          .foregroundStyle(VektorTheme.textPrimary)
          .lineLimit(1)
        Spacer(minLength: VektorTheme.Spacing.s)
        Text(updatedAt, format: .relative(presentation: .named))
          .font(VektorTypography.micro.monospacedDigit())
          .foregroundStyle(VektorTheme.textSecondary)
      }
      if !preview.isEmpty {
        Text(preview)
          .font(VektorTypography.callout)
          .foregroundStyle(VektorTheme.textSecondary)
          .lineLimit(2)
      }
    }
    .padding(.vertical, isCompact ? 5 : 9)
    .accessibilityElement(children: .combine)
  }
}

private struct ConversationEmptyStateView: View {
  let onStartChat: () -> Void

  @Environment(\.vektorAccent) private var accent

  var body: some View {
    VStack(spacing: VektorTheme.Spacing.m) {
      Image(systemName: "sparkles")
        .font(.title2.weight(.medium))
        .foregroundStyle(accent)
        .frame(width: 56, height: 56)
        .background(accent.opacity(0.12), in: Circle())
        .accessibilityHidden(true)

      VStack(spacing: VektorTheme.Spacing.s) {
        Text("Vektor")
          .font(VektorTypography.displayLarge)
          .foregroundStyle(VektorTheme.textPrimary)
        Text("Задайте вопрос, прикрепите фото задачи или продиктуйте сообщение голосом.")
          .font(VektorTypography.callout)
          .foregroundStyle(VektorTheme.textSecondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 290)
      }

      Button(action: onStartChat) {
        Label("Начать диалог", systemImage: "square.and.pencil")
      }
      .buttonStyle(.vkPrimary)
      .padding(.top, VektorTheme.Spacing.s)
    }
    .padding(VektorTheme.Spacing.xl)
  }
}
