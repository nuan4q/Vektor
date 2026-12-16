import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VektorCore

/// Minimalist Editorial Warm capsule composer: attachments strip, live mic level,
/// optional token budget popover, and terracotta Send / Stop button.
struct ComposerBar: View {
  @ObservedObject var model: ChatViewModel
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.vektorAccent) private var accent
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var photoItem: PhotosPickerItem?
  @State private var isPreparingPhoto = false
  @State private var showsAttachmentMenu = false
  @State private var showsPhotoLibrary = false
  @State private var showsFiles = false
  @State private var showsDocuments = false
  @State private var showsCamera = false
  @State private var cameraSolveMode = false
  @State private var showsBudgetPopover = false
  @FocusState private var isFocused: Bool

  private var matchingSlashPrompts: [SlashPrompt] {
    guard model.draft.hasPrefix("/"),
          !model.draft.contains("\n"),
          !model.draft.contains(" ") else {
      return []
    }
    let query = String(model.draft.dropFirst()).lowercased()
    if query.isEmpty {
      return settings.slashPrompts
    }
    return settings.slashPrompts.filter {
      $0.command.lowercased().hasPrefix(query) || $0.title.lowercased().contains(query)
    }
  }

  var body: some View {
    VStack(spacing: VektorTheme.Spacing.s) {
      if !matchingSlashPrompts.isEmpty {
        SlashCommandMenu(prompts: matchingSlashPrompts) { selected in
          model.draft = selected.template
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
      }

      if model.isSearchingWeb {
        HStack(spacing: 6) {
          ProgressView().controlSize(.mini)
          Text("Поиск в интернете (Tavily)…")
            .font(VektorTypography.micro)
            .foregroundStyle(VektorTheme.textSecondary)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, VektorTheme.Spacing.m)
      }

      if settings.showTokenCounter && !model.messages.isEmpty {
        contextRow
      }

      if !model.attachments.isEmpty || !model.fileAttachments.isEmpty {
        attachmentRow
          .transition(.opacity.combined(with: .move(edge: .bottom)))
      }

      HStack(alignment: .bottom, spacing: 2) {
        Button {
          showsAttachmentMenu = true
        } label: {
          Image(systemName: "plus")
            .font(.title3.weight(.medium))
            .foregroundStyle(VektorTheme.textSecondary)
            .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Прикрепить фото или документ")

        Button {
          if !settings.webSearchEnabled && !settings.hasTavilyAPIKey {
            model.banner = "Добавьте API-ключ Tavily в Настройках → Поиск в интернете."
          } else {
            withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
              settings.webSearchEnabled.toggle()
            }
          }
        } label: {
          Image(systemName: "globe")
            .font(.body.weight(settings.webSearchEnabled ? .semibold : .regular))
            .foregroundStyle(settings.webSearchEnabled ? accent : VektorTheme.textSecondary)
            .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(settings.webSearchEnabled ? "Поиск в интернете включён" : "Включить поиск в интернете")

        TextField("Сообщение…", text: $model.draft, axis: .vertical)
          .lineLimit(1...6)
          .font(VektorTypography.body)
          .foregroundStyle(VektorTheme.textPrimary)
          .textFieldStyle(.plain)
          .focused($isFocused)
          .submitLabel(settings.sendOnReturn ? .send : .return)
          .onSubmit {
            if settings.sendOnReturn {
              isFocused = false
              model.send()
            }
          }
          .padding(.vertical, 10)
          .accessibilityLabel("Поле сообщения")

        ComposerMicrophoneButton(
          localeIdentifier: settings.dictationLocale,
          onTranscribed: { text in
            model.draft = model.draft.isEmpty ? text : model.draft + " " + text
          },
          onError: { message in
            model.banner = message
          },
          onRecordingStarted: {
            model.banner = nil
          }
        )

        primaryButton
      }
      .padding(.horizontal, 6)
      .padding(.vertical, 4)
      .vkElevatedSurface(
        cornerRadius: VektorTheme.Radius.xl,
        fill: VektorTheme.surface,
        shadowRadius: 14,
        shadowY: 4
      )
      .padding(.horizontal, VektorTheme.Spacing.m)
      .padding(.bottom, VektorTheme.Spacing.s)
    }
    .animation(VektorTheme.snappySpring(reduceMotion: reduceMotion), value: model.attachments.count + model.fileAttachments.count)
    .animation(VektorTheme.snappySpring(reduceMotion: reduceMotion), value: matchingSlashPrompts.count)
    .padding(.top, VektorTheme.Spacing.s)
    .background(
      LinearGradient(
        colors: settings.chatBackgroundShader == .none
          ? [
              VektorTheme.background.opacity(0),
              VektorTheme.background.opacity(0.92),
              VektorTheme.background,
            ]
          : [
              VektorTheme.background.opacity(0),
              VektorTheme.background.opacity(0.45),
              VektorTheme.background.opacity(0.72),
            ],
        startPoint: .top,
        endPoint: .bottom
      )
      .ignoresSafeArea(edges: .bottom)
    )
    .overlay(alignment: .top) {
      if model.isTranscribing || isPreparingPhoto {
        ProgressView()
          .controlSize(.small)
          .padding(.top, 4)
      }
    }
    .onChange(of: photoItem) { _, newValue in
      guard let newValue else { return }
      isPreparingPhoto = true
      Task {
        defer { isPreparingPhoto = false }
        if let data = try? await newValue.loadTransferable(type: Data.self) {
          model.attach(imageData: data)
        }
        photoItem = nil
      }
    }
    .confirmationDialog("Прикрепить", isPresented: $showsAttachmentMenu, titleVisibility: .visible) {
      Button("Сфоткай задачу (решить)") {
        cameraSolveMode = true
        openCamera()
      }
      Button("Камера") {
        cameraSolveMode = false
        openCamera()
      }
      Button("Фотоплёнка") { showsPhotoLibrary = true }
      Button("Документ (PDF / текст / код)") { showsDocuments = true }
      Button("Изображение из Файлов") { showsFiles = true }
      Button("Отмена", role: .cancel) {}
    }
    .photosPicker(isPresented: $showsPhotoLibrary, selection: $photoItem, matching: .images)
    .fileImporter(
      isPresented: $showsFiles,
      allowedContentTypes: [.image],
      allowsMultipleSelection: false
    ) { result in
      importFile(result)
    }
    .fileImporter(
      isPresented: $showsDocuments,
      allowedContentTypes: [.pdf, .plainText, .sourceCode, .json, .commaSeparatedText],
      allowsMultipleSelection: false
    ) { result in
      importDocument(result)
    }
    .sheet(isPresented: $showsCamera) {
      CameraPicker { data in
        if cameraSolveMode {
          model.attachSolvePhoto(imageData: data)
        } else {
          model.attach(imageData: data)
        }
      }
      .ignoresSafeArea()
    }
  }

  private var contextRow: some View {
    HStack(spacing: VektorTheme.Spacing.s) {
      if model.contextWasTrimmed {
        Label("Старые сообщения обрезаны", systemImage: "scissors")
          .font(VektorTypography.micro)
          .foregroundStyle(VektorTheme.textSecondary)
      }
      Spacer(minLength: 0)
      Button {
        showsBudgetPopover = true
      } label: {
        VKChip(
          model.contextUsageText,
          tint: model.contextRatio > 0.8 ? VektorTheme.danger : VektorTheme.textSecondary
        )
      }
      .buttonStyle(.plain)
      .popover(isPresented: $showsBudgetPopover) {
        VStack(alignment: .leading, spacing: VektorTheme.Spacing.s) {
          Text("Бюджет контекста")
            .font(VektorTypography.rowTitle)
            .foregroundStyle(VektorTheme.textPrimary)
          LabeledContent("Использовано", value: "\(model.contextTokens) ток.")
          LabeledContent("Лимит", value: model.contextLimit == 0 ? "Без лимита" : "\(model.contextLimit) ток.")
          if model.contextWasTrimmed {
            Text("Часть ранних сообщений не отправляется, чтобы уместиться в лимит.")
              .font(VektorTypography.caption)
              .foregroundStyle(VektorTheme.textSecondary)
          }
        }
        .font(VektorTypography.callout)
        .padding(VektorTheme.Spacing.m)
        .frame(minWidth: 240)
        .presentationCompactAdaptation(.popover)
      }
    }
    .padding(.horizontal, VektorTheme.Spacing.m)
  }

  private var attachmentRow: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: VektorTheme.Spacing.s) {
        ForEach(model.attachments) { attachment in
          ZStack(alignment: .topTrailing) {
            AttachmentThumbnailView(
              attachment: attachment,
              size: 56,
              cornerRadius: VektorTheme.Radius.m
            )
            Button {
              model.removeAttachment(attachment.id)
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.caption)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.65))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Удалить фото")
          }
        }
        ForEach(model.fileAttachments) { file in
          HStack(spacing: 6) {
            Image(systemName: "doc.text.fill")
              .font(.caption)
              .foregroundStyle(accent)
            Text(file.filename)
              .font(VektorTypography.micro)
              .foregroundStyle(VektorTheme.textPrimary)
              .lineLimit(1)
            Button {
              model.removeFileAttachment(file.id)
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(VektorTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Удалить документ")
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .background(VektorTheme.surfaceSecondary, in: Capsule())
        }
      }
      .padding(.horizontal, VektorTheme.Spacing.m)
    }
  }

  @ViewBuilder
  private var primaryButton: some View {
    if model.isStreaming {
      Button {
        model.stop()
      } label: {
        Image(systemName: "stop.fill")
          .font(.subheadline.weight(.semibold))
          .frame(width: 36, height: 36)
          .background(VektorTheme.danger, in: RoundedRectangle(cornerRadius: VektorTheme.Radius.s, style: .continuous))
          .foregroundStyle(.white)
          .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Остановить ответ")
    } else {
      Button {
        isFocused = false
        model.send()
      } label: {
        Image(systemName: "arrow.up")
          .font(.subheadline.weight(.bold))
          .frame(width: 36, height: 36)
          .background(model.canSend ? accent : VektorTheme.textSecondary.opacity(0.25), in: Circle())
          .foregroundStyle(.white)
          .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!model.canSend)
      .animation(VektorTheme.snappySpring(reduceMotion: reduceMotion), value: model.canSend)
      .accessibilityLabel("Отправить")
    }
  }

  // MARK: - Attachments

  private func openCamera() {
    guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
      model.banner = "Камера недоступна на этом устройстве."
      return
    }
    showsCamera = true
  }

  private func importDocument(_ result: Result<[URL], Error>) {
    switch result {
    case .success(let urls):
      guard let url = urls.first else { return }
      let accessed = url.startAccessingSecurityScopedResource()
      defer {
        if accessed { url.stopAccessingSecurityScopedResource() }
      }
      model.attachDocument(url: url)
    case .failure(let error):
      model.banner = error.localizedDescription
    }
  }

  private func importFile(_ result: Result<[URL], Error>) {
    switch result {
    case .success(let urls):
      guard let url = urls.first else { return }
      isPreparingPhoto = true
      Task {
        defer { isPreparingPhoto = false }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
          if accessed { url.stopAccessingSecurityScopedResource() }
        }
        if let data = try? Data(contentsOf: url) {
          model.attach(imageData: data)
        } else {
          model.banner = "Не удалось прочитать выбранный файл."
        }
      }
    case .failure(let error):
      model.banner = error.localizedDescription
    }
  }
}

/// Isolated microphone button owning `LiveDictation` so high-frequency `audioLevel`
/// updates never invalidate `ComposerBar` or `TextField`, using GPU `scaleEffect`.
private struct ComposerMicrophoneButton: View {
  let localeIdentifier: String
  let onTranscribed: (String) -> Void
  let onError: (String) -> Void
  let onRecordingStarted: () -> Void

  @StateObject private var dictation = LiveDictation()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: toggleRecording) {
      ZStack {
        if dictation.isRecording {
          Circle()
            .fill(VektorTheme.danger.opacity(0.18))
            .frame(width: 34, height: 34)
            .scaleEffect(1 + CGFloat(reduceMotion ? 0 : dictation.audioLevel * 0.35))
            .animation(.easeOut(duration: 0.1), value: dictation.audioLevel)
        }
        Image(systemName: dictation.isRecording ? "stop.circle.fill" : "mic")
          .font(.title3)
          .foregroundStyle(dictation.isRecording ? VektorTheme.danger : VektorTheme.textSecondary)
          .contentTransition(.symbolEffect(.replace))
      }
      .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(dictation.isRecording ? "Остановить диктовку" : "Продиктовать сообщение")
  }

  private func toggleRecording() {
    if dictation.isRecording {
      Task {
        let text = (await dictation.stop()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onTranscribed(text)
      }
    } else {
      Task {
        await dictation.start(localeIdentifier: localeIdentifier)
        if let failure = dictation.failureMessage {
          onError(failure)
        } else if dictation.isRecording {
          onRecordingStarted()
        }
      }
    }
  }
}

/// Floating `/` slash-command picker shown right above the composer.
private struct SlashCommandMenu: View {
  let prompts: [SlashPrompt]
  let onSelect: (SlashPrompt) -> Void

  @Environment(\.vektorAccent) private var accent

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        ForEach(Array(prompts.enumerated()), id: \.element.id) { idx, item in
          Button {
            onSelect(item)
          } label: {
            HStack(spacing: 10) {
              Image(systemName: item.icon)
                .font(.footnote.weight(.medium))
                .foregroundStyle(accent)
                .frame(width: 22)
              Text("/\(item.command)")
                .font(VektorTypography.mono.weight(.semibold))
                .foregroundStyle(accent)
              Text(item.title)
                .font(VektorTypography.callout)
                .foregroundStyle(VektorTheme.textPrimary)
                .lineLimit(1)
              Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 42)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)

          if idx < prompts.count - 1 {
            Divider()
              .padding(.leading, 46)
          }
        }
      }
    }
    .frame(maxHeight: 220)
    .vkElevatedSurface(
      cornerRadius: VektorTheme.Radius.l,
      fill: VektorTheme.surface,
      shadowRadius: 12,
      shadowY: 4
    )
    .padding(.horizontal, VektorTheme.Spacing.m)
  }
}

/// Minimal camera sheet.
private struct CameraPicker: UIViewControllerRepresentable {
  let onImage: (Data) -> Void

  @Environment(\.dismiss) private var dismiss

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }

  final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
    private let parent: CameraPicker

    init(_ parent: CameraPicker) {
      self.parent = parent
    }

    func imagePickerController(
      _ picker: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      if let image = info[.originalImage] as? UIImage,
         let data = image.jpegData(compressionQuality: 0.9) {
        parent.onImage(data)
      }
      parent.dismiss()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      parent.dismiss()
    }
  }
}
