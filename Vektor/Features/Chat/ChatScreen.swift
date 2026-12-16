import SwiftUI
import SwiftData
import VektorCore

private struct LightboxPhotoPayload: Identifiable {
  let id = UUID()
  let data: Data
}

/// Editorial Warm chat transcript + floating jump-to-bottom button + minimalist composer.
struct ChatScreen: View {
  @ObservedObject var model: ChatViewModel
  var onOpenBranch: ((UUID) -> Void)? = nil

  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.vektorAccent) private var accent
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var isNearBottom: Bool = true
  @State private var didInitialScroll: Bool = false
  @State private var isSpeakingMessageID: UUID?
  @State private var editingMessageID: UUID?
  @State private var editingDraft: String = ""
  @State private var sharePayload: SharePayload?
  @State private var lightboxPhoto: LightboxPhotoPayload?
  @State private var artifactPreview: ArtifactPreviewPayload?

  private var lastAssistantID: UUID? {
    model.messages.last(where: { $0.role == .assistant })?.id
  }

  private var messageSpacing: CGFloat {
    settings.layoutDensity == .compact ? VektorTheme.Spacing.m : VektorTheme.Spacing.l
  }

  var body: some View {
    ScrollViewReader { proxy in
      ZStack(alignment: .bottomTrailing) {
        ChatShaderBackgroundView(
          shader: settings.chatBackgroundShader,
          isActive: model.isStreaming
        )

        ScrollView {
          LazyVStack(alignment: .leading, spacing: messageSpacing) {
            if model.isIncognito {
              IncognitoBannerView()
            }

            ForEach(model.messages) { message in
              MessageBubbleView(
                message: message,
                isStreaming: model.isStreaming,
                isSpeaking: isSpeakingMessageID == message.id,
                useSerifForAnswers: settings.useSerifForAnswers,
                answerDynamicTypeSize: settings.answerDynamicTypeSize,
                onRetry: { model.retry(message.id) },
                onSpeakToggle: { toggleSpeak(message) },
                onEdit: message.role == .user ? {
                  editingMessageID = message.id
                  editingDraft = message.text
                } : nil,
                onBranch: (!model.isIncognito && onOpenBranch != nil) ? {
                  if let branchID = model.branch(upTo: message.id) {
                    onOpenBranch?(branchID)
                  }
                } : nil,
                onTapImage: { data in
                  lightboxPhoto = LightboxPhotoPayload(data: data)
                }
              )
              .id(message.id)
            }

            if !model.isStreaming,
               settings.followUpSuggestionsEnabled,
               !model.followUpSuggestions.isEmpty {
              FollowUpSuggestionsView(suggestions: model.followUpSuggestions) { prompt in
                model.sendFollowUp(prompt)
              }
              .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if let banner = model.banner {
              ChatInlineBanner(text: banner) {
                withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
                  model.banner = nil
                }
              }
            }

            Color.clear
              .frame(height: 1)
              .id("transcript-bottom")
              .onAppear {
                isNearBottom = true
              }
              .onDisappear {
                isNearBottom = false
              }
          }
          .transaction { txn in
            if model.isStreaming {
              txn.animation = nil
            }
          }
          .frame(maxWidth: VektorTheme.readableWidth)
          .frame(maxWidth: .infinity)
          .padding(.vertical, VektorTheme.Spacing.m)
        }
        .background(Color.clear)
        .scrollDismissesKeyboard(.interactively)
        .environment(
          \.vektorPreviewArtifact,
          VektorArtifactPreviewAction { language, code in
            artifactPreview = ArtifactPreviewPayload(language: language, code: code)
          }
        )
        .overlay {
          if model.messages.isEmpty {
            ChatEmptyStateView(
              modelName: model.isIncognito ? "Временный чат" : (settings.activeGateway?.model ?? "Vektor"),
              isIncognito: model.isIncognito,
              onSelectPrompt: { prompt in
                model.draft = prompt
              }
            )
          }
        }

        if !isNearBottom && !model.messages.isEmpty {
          ScrollToBottomButton {
            scrollToBottom(proxy, animated: true)
          }
          .padding(.trailing, VektorTheme.Spacing.m)
          .padding(.bottom, VektorTheme.Spacing.s)
          .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
      }
      .animation(VektorTheme.snappySpring(reduceMotion: reduceMotion), value: isNearBottom)
      // Anchor to the TOP of the latest AI reply when a new message is added (never auto-drag to bottom during streaming).
      .onChange(of: model.messages.count) { _, _ in
        if settings.autoScrollEnabled {
          anchorToLatestAnswerTop(proxy, animated: true)
          Task { @MainActor in
            try? await Task.sleep(nanoseconds: 140_000_000)
            anchorToLatestAnswerTop(proxy, animated: false)
          }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        ComposerBar(model: model)
      }
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .principal) {
          ChatGatewayMenu(isIncognito: model.isIncognito, onSelectionChanged: { model.refreshContextUsage() })
        }
        if !model.messages.isEmpty {
          ToolbarItem(placement: .topBarTrailing) {
            Button {
              sharePayload = SharePayload(
                title: model.conversationTitle,
                text: model.exportMarkdown()
              )
            } label: {
              Image(systemName: "square.and.arrow.up")
                .font(.body)
                .foregroundStyle(VektorTheme.textPrimary)
                .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Поделиться чатом")
          }
        }
      }
      .sheet(item: $sharePayload) { payload in
        ActivityShareSheet(payload: payload)
          .presentationDetents([.medium, .large])
      }
      .sheet(item: $artifactPreview) { payload in
        ArtifactPreviewSheet(payload: payload)
      }
      .fullScreenCover(item: $lightboxPhoto) { payload in
        PhotoLightboxView(imageData: payload.data)
      }
      .alert("Редактировать сообщение", isPresented: Binding(
        get: { editingMessageID != nil },
        set: { if !$0 { editingMessageID = nil } }
      )) {
        TextField("Текст сообщения", text: $editingDraft, axis: .vertical)
        Button("Отправить заново") {
          if let id = editingMessageID {
            model.editAndRegenerate(messageID: id, newText: editingDraft)
          }
          editingMessageID = nil
        }
        Button("Отмена", role: .cancel) { editingMessageID = nil }
      }
      .sensoryFeedback(.success, trigger: model.completionTick) { _, _ in
        settings.hapticsEnabled
      }
      .task {
        model.load()
        app.synthesizer.onFinish {
          Task { @MainActor in
            isSpeakingMessageID = nil
          }
        }
        if !didInitialScroll {
          didInitialScroll = true
          // Two-pass anchor so LazyVStack finishes measuring Markdown/LaTeX heights and lands cleanly at line 1.
          try? await Task.sleep(nanoseconds: 60_000_000)
          anchorToLatestAnswerTop(proxy, animated: false)
          try? await Task.sleep(nanoseconds: 180_000_000)
          anchorToLatestAnswerTop(proxy, animated: false)
        }
      }
      .onChange(of: app.incomingMessageEvent) { _, event in
        guard !model.isIncognito, let event, event.conversationID == model.conversationID else { return }
        model.mergeIncomingMessage(event.message)
      }
      .onChange(of: app.syncedConversationID) { _, identifier in
        guard !model.isIncognito, identifier == model.conversationID else { return }
        model.reloadFromSync()
      }
      .onChange(of: settings.contextTokenLimit) { _, _ in
        model.refreshContextUsage()
      }
    }
  }

  private func toggleSpeak(_ message: ChatMessage) {
    if isSpeakingMessageID == message.id {
      model.stopSpeaking()
      isSpeakingMessageID = nil
    } else {
      isSpeakingMessageID = message.id
      model.speak(message)
    }
  }

  private func anchorToLatestAnswerTop(_ proxy: ScrollViewProxy, animated: Bool) {
    guard let targetID = lastAssistantID ?? model.messages.last?.id else { return }
    if animated, !reduceMotion {
      withAnimation(.easeOut(duration: 0.2)) {
        proxy.scrollTo(targetID, anchor: .top)
      }
    } else {
      proxy.scrollTo(targetID, anchor: .top)
    }
  }

  private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
    if animated, !reduceMotion {
      withAnimation(.easeOut(duration: 0.22)) {
        proxy.scrollTo("transcript-bottom", anchor: .bottom)
      }
    } else {
      proxy.scrollTo("transcript-bottom", anchor: .bottom)
    }
  }
}

// MARK: - Extracted Subviews

private struct IncognitoBannerView: View {
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "eye.slash")
        .font(.footnote.weight(.medium))
        .foregroundStyle(VektorTheme.textSecondary)
      Text("Временный чат: не сохраняется в историю и не передаётся на часы.")
        .font(VektorTypography.micro)
        .foregroundStyle(VektorTheme.textSecondary)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(VektorTheme.surfaceSecondary, in: RoundedRectangle(cornerRadius: VektorTheme.Radius.m, style: .continuous))
    .padding(.horizontal, VektorTheme.Spacing.m)
  }
}

private struct FollowUpSuggestionsView: View {
  let suggestions: [String]
  let onSelect: (String) -> Void

  @Environment(\.vektorAccent) private var accent

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(suggestions, id: \.self) { item in
        Button {
          onSelect(item)
        } label: {
          HStack(spacing: 8) {
            Image(systemName: "arrow.turn.down.right")
              .font(.caption.weight(.semibold))
              .foregroundStyle(accent)
            Text(item)
              .font(.footnote.weight(.medium))
              .foregroundStyle(VektorTheme.textPrimary)
              .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 9)
          .background(VektorTheme.surfaceSecondary, in: RoundedRectangle(cornerRadius: VektorTheme.Radius.m, style: .continuous))
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, VektorTheme.Spacing.m)
  }
}

private struct ChatEmptyStateView: View {
  let modelName: String
  let isIncognito: Bool
  let onSelectPrompt: (String) -> Void

  @Environment(\.vektorAccent) private var accent

  private static let starterPrompts: [(title: String, icon: String, prompt: String)] = [
    ("Объясни просто", "lightbulb", "Объясни простыми словами "),
    ("Помоги с кодом", "chevron.left.forwardslash.chevron.right", "Помоги разобраться с кодом: "),
    ("Краткий разбор", "list.bullet.rectangle", "Сделай краткую выжимку по теме: "),
  ]

  var body: some View {
    VStack(spacing: VektorTheme.Spacing.m) {
      if isIncognito {
        Image(systemName: "eye.slash")
          .font(.title2.weight(.medium))
          .foregroundStyle(VektorTheme.textSecondary)
          .frame(width: 52, height: 52)
          .background(VektorTheme.surfaceSecondary, in: Circle())
      }

      VStack(spacing: VektorTheme.Spacing.s) {
        Text(modelName)
          .font(VektorTypography.editorialTitle)
          .foregroundStyle(VektorTheme.textPrimary)
        Text(
          isIncognito
            ? "Сообщения исчезнут сразу после закрытия этого экрана."
            : "Спросите о чём угодно, прикрепите фото или введите «/» для быстрой команды."
        )
        .font(VektorTypography.callout)
        .foregroundStyle(VektorTheme.textSecondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 280)
      }

      VStack(spacing: VektorTheme.Spacing.s) {
        ForEach(Self.starterPrompts, id: \.title) { item in
          Button {
            onSelectPrompt(item.prompt)
          } label: {
            HStack(spacing: 8) {
              Image(systemName: item.icon)
                .font(.footnote.weight(.medium))
                .foregroundStyle(accent)
              Text(item.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(VektorTheme.textPrimary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(VektorTheme.surfaceSecondary, in: Capsule())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.top, VektorTheme.Spacing.xs)
    }
    .padding(VektorTheme.Spacing.l)
  }
}

private struct ChatInlineBanner: View {
  let text: String
  let onDismiss: () -> Void

  var body: some View {
    HStack(spacing: VektorTheme.Spacing.s) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(VektorTheme.danger)
      Text(text)
        .font(VektorTypography.caption)
        .foregroundStyle(VektorTheme.textPrimary)
      Spacer(minLength: 0)
      Button(action: onDismiss) {
        Image(systemName: "xmark")
          .font(.caption.weight(.semibold))
          .foregroundStyle(VektorTheme.textSecondary)
          .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Закрыть предупреждение")
    }
    .padding(.leading, VektorTheme.Spacing.m)
    .padding(.trailing, VektorTheme.Spacing.xs)
    .padding(.vertical, VektorTheme.Spacing.xs)
    .vkElevatedSurface(
      cornerRadius: VektorTheme.Radius.m,
      fill: VektorTheme.surfaceSecondary,
      shadowRadius: 8,
      shadowY: 2
    )
    .padding(.horizontal, VektorTheme.Spacing.m)
  }
}

private struct ScrollToBottomButton: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "arrow.down")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(VektorTheme.textPrimary)
        .frame(width: 40, height: 40)
        .vkElevatedSurface(
          cornerRadius: 20,
          fill: VektorTheme.surface,
          shadowRadius: 10,
          shadowY: 3
        )
        .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Прокрутить вниз")
  }
}

private struct ChatGatewayMenu: View {
  @EnvironmentObject private var settings: SettingsStore
  let isIncognito: Bool
  let onSelectionChanged: () -> Void

  var body: some View {
    Menu {
      Section("Шлюз и модель") {
        ForEach(settings.gateways) { gateway in
          Button {
            settings.setActive(gateway.id)
            onSelectionChanged()
          } label: {
            if settings.activeGateway?.id == gateway.id {
              Label("\(gateway.name) · \(gateway.model)", systemImage: "checkmark")
            } else {
              Text("\(gateway.name) · \(gateway.model)")
            }
          }
        }
      }

      Section("Пресет") {
        ForEach(settings.presets) { preset in
          Button {
            settings.activePresetID = preset.id
            onSelectionChanged()
          } label: {
            if settings.activePreset?.id == preset.id {
              Label(preset.name, systemImage: "checkmark")
            } else {
              Label(preset.name, systemImage: preset.icon)
            }
          }
        }
      }
    } label: {
      let modelTitle = settings.activeGateway?.model ?? "Выбрать модель"
      let presetSuffix = (settings.activePreset?.isBuiltIn == true && settings.activePreset?.name == "Обычный")
        ? ""
        : " · \(settings.activePreset?.name ?? "")"
      VKChip(
        modelTitle + presetSuffix,
        systemImage: isIncognito ? "eye.slash" : nil,
        showChevron: true
      )
    }
    .accessibilityLabel("Выбор шлюза, модели и пресета")
  }
}

/// Builds a chat model from the environment so a destination view does not need a
/// pre-made object graph at navigation time.
struct ChatScreenContainer: View {
  let conversationID: UUID?
  var isIncognito: Bool = false
  var initialDraft: String = ""
  var onOpenBranch: ((UUID) -> Void)? = nil

  @Environment(\.modelContext) private var context
  @EnvironmentObject private var app: AppModel
  @State private var model: ChatViewModel?

  var body: some View {
    Group {
      if let model {
        ChatScreen(model: model, onOpenBranch: onOpenBranch)
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(VektorTheme.background)
      }
    }
    .onAppear {
      guard model == nil else { return }
      model = ChatViewModel(
        conversationID: conversationID,
        repository: ChatRepository(context: context),
        settings: app.settings,
        sync: app.sync,
        synthesizer: app.synthesizer,
        isIncognito: isIncognito,
        initialDraft: initialDraft
      )
    }
  }
}
