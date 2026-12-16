import SwiftUI
import VektorCore
import WatchKit

/// Minimalist Editorial Warm watch thread:
/// - Pure white LaTeX & prose on OLED black with explicit text size scaling
/// - Native `TextFieldLink` keyboard button (no ugly intermediate text box) + 1-tap voice button
/// - Smart scroll: anchors to the first lines of the AI's answer on open and when a reply starts,
///   never fighting the user by auto-scrolling to the bottom during streaming.
struct WatchConversationThreadView: View {
  @EnvironmentObject private var store: WatchStore
  @Environment(\.vektorAccent) private var accent
  @Environment(\.isLuminanceReduced) private var dimmed
  let conversationID: UUID
  var opensComposerOnAppear: Bool = false

  @State private var draft = ""
  @State private var showsModelPicker = false
  @State private var didInitialScroll = false

  private var messages: [ChatMessage] { store.messages(for: conversationID) }
  private var isStreamingHere: Bool { store.isStreaming && store.streamingConversationID == conversationID }

  private var title: String {
    store.conversation(id: conversationID)?.title ?? "Новый чат"
  }

  private var lastAssistantID: UUID? {
    messages.last(where: { $0.role == .assistant })?.id
  }

  private var lastAnswer: String {
    if isStreamingHere, !store.streamingText.isEmpty {
      return store.streamingText
    }
    return messages.last(where: { $0.role == .assistant && !$0.text.isEmpty })?.text ?? "Готов к вопросу"
  }

  private var userFontSize: CGFloat {
    let clamped = min(3, max(-2, store.preferences.textSizeStep))
    let sizes: [CGFloat] = [11.5, 13, 14.5, 16, 18, 20]
    return sizes[clamped + 2]
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if dimmed && store.preferences.aodLastAnswerOnly {
            Text(lastAnswer)
              .font(.system(size: userFontSize))
              .lineLimit(6)
              .foregroundStyle(VektorTheme.textSecondary)
              .privacySensitive()
          } else {
            if messages.isEmpty && !store.isRecordingVoice && !store.isTranscribingVoice {
              emptyPromptHint
            }

            ForEach(messages) { message in
              let isThisStreaming = isStreamingHere && store.streamingMessageID == message.id
              WatchMessageRow(
                message: message,
                displayedText: isThisStreaming ? store.streamingText : message.text,
                displayedReasoning: isThisStreaming ? store.streamingReasoning : (message.reasoning ?? ""),
                reasoningDuration: isThisStreaming ? store.streamingReasoningDuration : message.reasoningDuration,
                isLatestAssistant: message.id == lastAssistantID,
                isThisStreaming: isThisStreaming,
                isSearchingWeb: isThisStreaming && store.isSearchingWeb,
                textSizeStep: store.preferences.textSizeStep,
                useSerif: store.preferences.useSerifForAnswers,
                userFontSize: userFontSize,
                onRetryPending: { store.retryPending() },
                onRetryConversation: { store.retry(conversationID: conversationID) }
              )
              .id(message.id)
            }

            if !isStreamingHere {
              composerPanel
                .padding(.top, 6)
            }
          }
          Color.clear
            .frame(height: 1)
            .id("thread-end")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
      }
      // Anchor ONCE to the top of the new AI reply when a message is added —
      // never auto-scroll to the bottom during streaming so you can read from line 1.
      .onChange(of: messages.count) { _, _ in
        scrollToLatestAnswerTop(proxy, animated: true)
        Task { @MainActor in
          try? await Task.sleep(nanoseconds: 160_000_000)
          scrollToLatestAnswerTop(proxy, animated: false)
        }
      }
      .navigationTitle(title)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            showsModelPicker = true
          } label: {
            Image(systemName: "slider.horizontal.3")
              .foregroundStyle(.white)
          }
          .accessibilityLabel("Шлюз и модель")
        }

        if isStreamingHere {
          ToolbarItem(placement: .bottomBar) {
            Button {
              store.stop()
            } label: {
              Label("Стоп", systemImage: "stop.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
            }
            .tint(VektorTheme.danger)
            .accessibilityLabel("Остановить ответ")
          }
        }
      }
      .sheet(isPresented: $showsModelPicker) {
        WatchModelPickerView(embedded: false)
          .environmentObject(store)
          .tint(accent)
          .environment(\.vektorAccent, accent)
      }
      .sensoryFeedback(.success, trigger: store.completionTick) { _, _ in
        store.preferences.hapticsEnabled
      }
      .task {
        if store.conversation(id: conversationID) != nil {
          store.requestSnapshot(for: conversationID)
        }
        if !didInitialScroll {
          didInitialScroll = true
          try? await Task.sleep(nanoseconds: 60_000_000)
          scrollToLatestAnswerTop(proxy, animated: false)
          try? await Task.sleep(nanoseconds: 200_000_000)
          scrollToLatestAnswerTop(proxy, animated: false)
        }
      }
      .containerBackground(for: .navigation) { Color.black }
    }
  }

  private func scrollToLatestAnswerTop(_ proxy: ScrollViewProxy, animated: Bool = true) {
    guard let targetID = lastAssistantID ?? messages.last?.id else { return }
    if animated {
      withAnimation(.easeOut(duration: 0.2)) {
        proxy.scrollTo(targetID, anchor: .top)
      }
    } else {
      proxy.scrollTo(targetID, anchor: .top)
    }
  }

  private var emptyPromptHint: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let model = store.activeGateway?.model {
        HStack(spacing: 5) {
          Circle().fill(accent).frame(width: 5, height: 5)
          Text(model)
            .font(.caption2)
            .foregroundStyle(VektorTheme.textSecondary)
            .lineLimit(1)
        }
      }
      Text("Нажмите «Сказать» для голоса или выберите клавиатуру.")
        .font(.footnote)
        .foregroundStyle(VektorTheme.textSecondary)
    }
    .padding(.vertical, 6)
  }

  // MARK: - Minimalist Composer (1-tap Voice + Native TextFieldLink Keyboard)

  private var formattedDuration: String {
    let mins = store.voiceRecordingSeconds / 60
    let secs = store.voiceRecordingSeconds % 60
    return String(format: "%d:%02d", mins, secs)
  }

  @ViewBuilder
  private var composerPanel: some View {
    VStack(alignment: .leading, spacing: 8) {
      if store.isRecordingVoice {
        recordingCard
      } else if store.isTranscribingVoice {
        transcribingCard
      } else if canSendDraft {
        draftReviewCard
      } else {
        idleActionRow
      }

      if let banner = store.banner {
        Text(banner)
          .font(.caption2)
          .foregroundStyle(VektorTheme.danger)
          .padding(.horizontal, 2)
      }
    }
  }

  private var idleActionRow: some View {
    HStack(spacing: 8) {
      Button {
        store.startVoiceDictation()
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "mic.fill")
            .font(.footnote.weight(.semibold))
          Text("Сказать")
            .font(.footnote.weight(.semibold))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 40)
        .background(accent, in: Capsule())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Голосовой ввод")

      // Native watchOS TextFieldLink: opens the clean system keyboard/Scribble/dictation sheet
      // directly on tap with zero ugly intermediate text box.
      TextFieldLink(prompt: Text("Сообщение…")) {
        Image(systemName: "keyboard")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.white)
          .frame(width: 40, height: 40)
          .background(VektorTheme.surfaceSecondary, in: Circle())
      } onSubmit: { text in
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.banner = nil
        if !store.send(trimmed, in: conversationID) {
          draft = trimmed
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Ввести с клавиатуры")
    }
  }

  private var recordingCard: some View {
    VStack(spacing: 8) {
      HStack(spacing: 6) {
        Circle()
          .fill(VektorTheme.danger)
          .frame(width: 8, height: 8)
        Text("Запись \(formattedDuration)")
          .font(.footnote.monospacedDigit().weight(.medium))
          .foregroundStyle(.white)
          .contentTransition(.numericText())
        Spacer(minLength: 0)
      }

      HStack(spacing: 8) {
        Button {
          finishVoiceDictation()
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "stop.fill")
              .font(.caption.weight(.bold))
            Text("Готово")
              .font(.footnote.weight(.semibold))
          }
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity, minHeight: 38)
          .background(VektorTheme.danger, in: Capsule())
        }
        .buttonStyle(.plain)

        Button {
          store.cancelVoiceDictation()
        } label: {
          Image(systemName: "xmark")
            .font(.caption.weight(.bold))
            .foregroundStyle(VektorTheme.textSecondary)
            .frame(width: 38, height: 38)
            .background(VektorTheme.surfaceSecondary, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Отмена записи")
      }
    }
    .padding(10)
    .background(VektorTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private var transcribingCard: some View {
    HStack(spacing: 8) {
      ProgressView()
        .controlSize(.mini)
        .tint(accent)
      Text("Распознавание речи…")
        .font(.footnote)
        .foregroundStyle(VektorTheme.textSecondary)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background(VektorTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  /// Shown only when `autoSendAfterDictation` is off (or a send failed) so the user can review/send.
  private var draftReviewCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(draft)
        .font(.footnote)
        .foregroundStyle(.white)
        .lineLimit(3)
        .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: 8) {
        Button(action: sendDraft) {
          HStack(spacing: 5) {
            Image(systemName: "arrow.up")
              .font(.caption.weight(.bold))
            Text("Отправить")
              .font(.footnote.weight(.semibold))
          }
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity, minHeight: 36)
          .background(accent, in: Capsule())
        }
        .buttonStyle(.plain)

        Button {
          draft = ""
        } label: {
          Image(systemName: "xmark")
            .font(.caption.weight(.bold))
            .foregroundStyle(VektorTheme.textSecondary)
            .frame(width: 36, height: 36)
            .background(VektorTheme.surfaceSecondary, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Очистить черновик")
      }
    }
    .padding(10)
    .background(VektorTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private var canSendDraft: Bool {
    !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func finishVoiceDictation() {
    Task {
      if let text = await store.stopVoiceDictation() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if store.preferences.autoSendAfterDictation {
          if !store.send(trimmed, in: conversationID) {
            draft = trimmed
          }
        } else {
          draft = draft.isEmpty ? trimmed : draft + " " + trimmed
        }
      }
    }
  }

  private func sendDraft() {
    let outgoing = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !outgoing.isEmpty else { return }
    store.banner = nil
    if store.send(outgoing, in: conversationID) {
      draft = ""
    }
  }
}

// MARK: - Extracted Message Row (isolates streaming invalidation to the active row)

private struct WatchMessageRow: View {
  let message: ChatMessage
  let displayedText: String
  let displayedReasoning: String
  let reasoningDuration: Double?
  let isLatestAssistant: Bool
  let isThisStreaming: Bool
  let isSearchingWeb: Bool
  let textSizeStep: Int
  let useSerif: Bool
  let userFontSize: CGFloat
  let onRetryPending: () -> Void
  let onRetryConversation: () -> Void

  @Environment(\.vektorAccent) private var accent
  @State private var showReasoning = false

  var body: some View {
    switch message.role {
    case .user:
      HStack {
        Spacer(minLength: 16)
        Text(message.text)
          .font(.system(size: userFontSize))
          .foregroundStyle(.white)
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .background(VektorTheme.surfaceSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel("Вы: \(message.text)")

    case .system:
      EmptyView()

    case .assistant:
      let effectiveStep = isLatestAssistant ? textSizeStep : max(-2, textSizeStep - 1)
      let markdownStyle = NativeMathMarkdownView.Style.watch(
        textSizeStep: effectiveStep,
        useSerif: useSerif
      )

      VStack(alignment: .leading, spacing: 5) {
        if let model = message.model, !model.isEmpty, isLatestAssistant {
          HStack(spacing: 5) {
            Circle().fill(accent).frame(width: 5, height: 5)
            Text(model)
              .font(.caption2.weight(.medium))
              .foregroundStyle(VektorTheme.textSecondary)
              .lineLimit(1)
          }
        }

        if !displayedReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            Button {
              showReasoning.toggle()
            } label: {
              HStack(spacing: 4) {
                Image(systemName: "brain")
                  .font(.caption2)
                  .foregroundStyle(accent)
                if isThisStreaming && displayedText.isEmpty {
                  Text("Размышляет…")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VektorTheme.textSecondary)
                } else if let dur = reasoningDuration, dur >= 0.5 {
                  Text("Мысли · \(Int(dur.rounded()))с")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VektorTheme.textSecondary)
                } else {
                  Text("Мысли")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VektorTheme.textSecondary)
                }
                Spacer(minLength: 2)
                Image(systemName: showReasoning ? "chevron.up" : "chevron.down")
                  .font(.system(size: 9, weight: .semibold))
                  .foregroundStyle(VektorTheme.textSecondary)
              }
              .padding(.horizontal, 8)
              .padding(.vertical, 5)
              .background(VektorTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            if showReasoning {
              Text(displayedReasoning)
                .font(.caption2)
                .foregroundStyle(VektorTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(VektorTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
          }
        }

        if !displayedText.isEmpty {
          NativeMathMarkdownView(displayedText, style: markdownStyle)
            .foregroundStyle(VektorTheme.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}