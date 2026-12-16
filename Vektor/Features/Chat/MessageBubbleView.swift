import SwiftUI
import UIKit
import VektorCore

/// Editorial Warm message presentation:
/// - User message: right-aligned soft surfaceSecondary bubble (radius 16) with hairline border.
/// - Assistant message: full-width editorial document with no bubble, generous breathing room,
///   inline StreamingIndicator, inline failure + Retry, and subtle action row.
struct MessageBubbleView: View {
  let message: ChatMessage
  let isStreaming: Bool
  let isSpeaking: Bool
  let useSerifForAnswers: Bool
  let answerDynamicTypeSize: DynamicTypeSize
  let onRetry: () -> Void
  let onSpeakToggle: () -> Void
  let onEdit: (() -> Void)?
  var onBranch: (() -> Void)? = nil
  var onTapImage: ((Data) -> Void)? = nil

  @Environment(\.vektorAccent) private var accent
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var copiedRecently = false
  @State private var copyResetTick = 0

  private var isUser: Bool { message.role == .user }

  var body: some View {
    Group {
      if isUser {
        userRow
      } else {
        assistantEditorialBlock
      }
    }
    .padding(.horizontal, VektorTheme.Spacing.m)
  }

  // MARK: - User Bubble

  private var userRow: some View {
    HStack(alignment: .bottom, spacing: 0) {
      Spacer(minLength: 56)

      VStack(alignment: .leading, spacing: VektorTheme.Spacing.s) {
        if !message.attachments.isEmpty {
          attachmentStrip
        }
        if !message.fileAttachments.isEmpty {
          VStack(alignment: .leading, spacing: 4) {
            ForEach(message.fileAttachments) { file in
              Label(file.filename, systemImage: "doc.text.fill")
                .font(VektorTypography.micro)
                .foregroundStyle(VektorTheme.textSecondary)
                .lineLimit(1)
            }
          }
        }
        if !message.text.isEmpty {
          Text(message.text)
            .font(VektorTypography.body)
            .foregroundStyle(VektorTheme.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.horizontal, VektorTheme.Spacing.m)
      .padding(.vertical, 12)
      .background(
        VektorTheme.surfaceSecondary,
        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
      )
      .contextMenu {
        Button {
          copyText()
        } label: {
          Label("Копировать", systemImage: "doc.on.doc")
        }
        if let onEdit, !isStreaming {
          Button {
            onEdit()
          } label: {
            Label("Редактировать", systemImage: "pencil")
          }
        }
        if let onBranch, !isStreaming {
          Button {
            onBranch()
          } label: {
            Label("Ответвить отсюда", systemImage: "arrow.triangle.branch")
          }
        }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Ваше сообщение")
    }
  }

  // MARK: - Assistant Editorial Block (No Bubble)

  private var assistantEditorialBlock: some View {
    VStack(alignment: .leading, spacing: VektorTheme.Spacing.s) {
      if let modelName = message.model, !modelName.isEmpty {
        HStack(spacing: 6) {
          Circle()
            .fill(accent)
            .frame(width: 6, height: 6)
          Text(modelName)
            .font(VektorTypography.micro.weight(.medium))
            .foregroundStyle(VektorTheme.textSecondary)
            .lineLimit(1)
        }
      }

      if let reasoning = message.reasoning, !reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        ReasoningDisclosureView(
          reasoning: reasoning,
          duration: message.reasoningDuration,
          isActivelyThinking: message.status == .streaming && message.text.isEmpty
        )
      }

      if message.text.isEmpty, message.status == .streaming {
        if (message.reasoning ?? "").isEmpty {
          StreamingIndicator(label: "Думает…")
            .padding(.vertical, VektorTheme.Spacing.xs)
        }
      } else if !message.text.isEmpty {
        NativeMathMarkdownView(message.text, style: .chat)
          .fontDesign(useSerifForAnswers ? .serif : .default)
          .environment(\.dynamicTypeSize, answerDynamicTypeSize)
          .foregroundStyle(VektorTheme.textPrimary)
          .fixedSize(horizontal: false, vertical: true)

        if message.status == .streaming {
          StreamingIndicator()
            .padding(.top, 2)
        }
      }

      if let failure = message.failureMessage, message.status == .failed {
        failureBlock(failure)
      } else if message.status == .stopped {
        stoppedRow
      }

      if !message.sources.isEmpty {
        sourcesStrip
      }

      if message.status == .complete, !message.text.isEmpty {
        actionRow
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contextMenu {
      if !message.text.isEmpty {
        Button {
          copyText()
        } label: {
          Label("Копировать", systemImage: "doc.on.doc")
        }
        Button {
          onSpeakToggle()
        } label: {
          Label(isSpeaking ? "Остановить озвучку" : "Озвучить", systemImage: isSpeaking ? "stop.fill" : "speaker.wave.2")
        }
        ShareLink(item: message.text) {
          Label("Поделиться", systemImage: "square.and.arrow.up")
        }
      }
      if !isStreaming {
        Button {
          onRetry()
        } label: {
          Label("Повторить", systemImage: "arrow.clockwise")
        }
        if let onBranch {
          Button {
            onBranch()
          } label: {
            Label("Ответвить отсюда", systemImage: "arrow.triangle.branch")
          }
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Ответ ассистента")
  }

  // MARK: - Subcomponents

  private var attachmentStrip: some View {
    HStack(spacing: 6) {
      ForEach(message.attachments) { attachment in
        Button {
          if let data = attachment.data {
            onTapImage?(data)
          }
        } label: {
          AttachmentThumbnailView(
            attachment: attachment,
            size: 96,
            cornerRadius: VektorTheme.Radius.m
          )
        }
        .buttonStyle(.plain)
      }
    }
  }

  private func failureBlock(_ failure: String) -> some View {
    VStack(alignment: .leading, spacing: VektorTheme.Spacing.s) {
      HStack(alignment: .top, spacing: 6) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(VektorTheme.danger)
          .font(.footnote)
          .padding(.top, 2)
        Text(failure)
          .font(VektorTypography.caption)
          .foregroundStyle(VektorTheme.danger)
      }

      Button(action: onRetry) {
        Label("Повторить", systemImage: "arrow.clockwise")
      }
      .buttonStyle(.vkQuiet)
      .disabled(isStreaming)
    }
    .padding(.top, VektorTheme.Spacing.xs)
  }

  private var stoppedRow: some View {
    HStack(spacing: VektorTheme.Spacing.s) {
      Label("Остановлено", systemImage: "stop.circle")
        .font(VektorTypography.caption)
        .foregroundStyle(VektorTheme.textSecondary)
      Button("Повторить", action: onRetry)
        .font(VektorTypography.caption.weight(.semibold))
        .foregroundStyle(accent)
        .disabled(isStreaming)
    }
    .padding(.top, VektorTheme.Spacing.xs)
  }

  private var sourcesStrip: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        ForEach(message.sources) { source in
          if let url = URL(string: source.url) {
            Link(destination: url) {
              VKChip(source.domain, systemImage: "globe")
            }
          }
        }
      }
    }
    .padding(.top, 4)
  }

  private var actionRow: some View {
    HStack(spacing: 0) {
      actionIconButton(
        systemImage: copiedRecently ? "checkmark" : "doc.on.doc",
        label: copiedRecently ? "Скопировано" : "Копировать",
        tint: copiedRecently ? VektorTheme.success : VektorTheme.textSecondary,
        action: copyText
      )

      actionIconButton(
        systemImage: isSpeaking ? "stop.fill" : "speaker.wave.2",
        label: isSpeaking ? "Остановить озвучку" : "Озвучить",
        tint: isSpeaking ? accent : VektorTheme.textSecondary,
        action: onSpeakToggle
      )

      actionIconButton(
        systemImage: "arrow.clockwise",
        label: "Повторить",
        tint: VektorTheme.textSecondary,
        action: onRetry
      )
      .disabled(isStreaming)

      ShareLink(item: message.text) {
        Image(systemName: "square.and.arrow.up")
          .font(.footnote)
          .foregroundStyle(VektorTheme.textSecondary)
          .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
          .contentShape(Rectangle())
      }
      .accessibilityLabel("Поделиться ответом")

      Spacer(minLength: 0)

      if let usage = message.usage, usage.totalTokens > 0 {
        Text("\(usage.totalTokens) ток.")
          .font(VektorTypography.mono)
          .foregroundStyle(VektorTheme.textSecondary.opacity(0.8))
      }
    }
    .padding(.leading, -10)
    .padding(.top, 2)
    .task(id: copyResetTick) {
      guard copiedRecently else { return }
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      guard !Task.isCancelled else { return }
      withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
        copiedRecently = false
      }
    }
  }

  private func actionIconButton(
    systemImage: String,
    label: String,
    tint: Color,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.footnote)
        .foregroundStyle(tint)
        .contentTransition(.symbolEffect(.replace))
        .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }

  private func copyText() {
    UIPasteboard.general.string = message.text
    withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
      copiedRecently = true
    }
    copyResetTick += 1
  }
}

/// Collapsible card showing a reasoning model's chain of thought (`reasoning_content` / `<think>`).
private struct ReasoningDisclosureView: View {
  let reasoning: String
  let duration: Double?
  let isActivelyThinking: Bool

  @Environment(\.vektorAccent) private var accent
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isExpanded: Bool = false

  private var headerLabel: String {
    if isActivelyThinking {
      return "Размышляет…"
    }
    if let duration, duration >= 0.5 {
      let secs = Int(duration.rounded())
      return "Размышления · \(secs) сек"
    }
    return "Размышления"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
          isExpanded.toggle()
        }
      } label: {
        HStack(spacing: 6) {
          if isActivelyThinking {
            ProgressView()
              .controlSize(.mini)
              .tint(accent)
          } else {
            Image(systemName: "brain")
              .font(.caption.weight(.medium))
              .foregroundStyle(accent)
          }
          Text(headerLabel)
            .font(.footnote.weight(.medium))
            .foregroundStyle(VektorTheme.textSecondary)
          Spacer(minLength: 0)
          Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(VektorTheme.textSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if isExpanded {
        Text(reasoning.trimmingCharacters(in: .whitespacesAndNewlines))
          .font(VektorTypography.caption)
          .foregroundStyle(VektorTheme.textSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 12)
          .padding(.bottom, 10)
          .transition(.opacity)
      }
    }
    .background(
      VektorTheme.surfaceSecondary.opacity(0.75),
      in: RoundedRectangle(cornerRadius: VektorTheme.Radius.m, style: .continuous)
    )
    .accessibilityElement(children: .contain)
  }
}
