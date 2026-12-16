import SwiftUI
import VektorCore

/// Create or edit one gateway, including its token, pinning, watch sync, and speech endpoint.
struct GatewayEditorView: View {
  @EnvironmentObject private var app: AppModel
  @Environment(\.dismiss) private var dismiss

  let existing: GatewayConfig?

  @State private var name = ""
  @State private var preset: GatewayPreset = .openAICompatible
  @State private var baseURL = ""
  @State private var model = ""
  @State private var token = ""
  @State private var systemPrompt = ""
  @State private var temperature = 0.7
  @State private var maxTokens = 2048
  @State private var pinningEnabled = false
  @State private var pinningHashes = ""
  @State private var syncToWatch = true
  @State private var speechProvider: SpeechProvider = .openAIWhisper
  @State private var speechModel = "whisper-1"
  @State private var speechBaseURL = ""
  @State private var saveError: String?

  @State private var availableModels: [String] = []
  @State private var isLoadingModels = false
  @State private var modelsError: String?

  private enum TestState: Equatable {
    case idle
    case running
    case success(String)
    case failure(String)
  }

  @State private var testState: TestState = .idle

  private var isEditing: Bool { existing != nil }

  private var modelFetchKey: String {
    baseURL.trimmingCharacters(in: .whitespaces)
      + "|"
      + token.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var canSave: Bool {
    !name.trimmingCharacters(in: .whitespaces).isEmpty
      && !model.trimmingCharacters(in: .whitespaces).isEmpty
      && URL(string: baseURL.trimmingCharacters(in: .whitespaces))?.scheme != nil
  }

  var body: some View {
    Form {
      Section("Шлюз") {
        TextField("Название", text: $name)
          .textInputAutocapitalization(.words)
        Picker("Пресет", selection: $preset) {
          ForEach(GatewayPreset.allCases) { preset in
            Text(preset.displayName).tag(preset)
          }
        }
        .onChange(of: preset) { _, newValue in
          applyPresetDefaults(newValue)
        }
        TextField("Base URL", text: $baseURL)
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        SecureField("Bearer-токен", text: $token)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        Toggle("Передавать на Apple Watch", isOn: $syncToWatch)
      }

      Section {
        if !availableModels.isEmpty {
          Picker("Доступная модель", selection: $model) {
            ForEach(availableModels, id: \.self) { id in
              Text(id).tag(id)
            }
            if !model.isEmpty, !availableModels.contains(model) {
              Text("\(model) (текущая)").tag(model)
            }
          }
        }
        HStack {
          TextField("ID модели", text: $model)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          if isLoadingModels {
            ProgressView()
              .controlSize(.small)
              .accessibilityLabel("Загрузка моделей")
          } else {
            Button {
              Task { await fetchModels(force: true) }
            } label: {
              Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Обновить список моделей")
          }
        }
        if let modelsError {
          Text(modelsError)
            .font(.footnote)
            .foregroundStyle(VektorTheme.danger)
        }
      } header: {
        Text("Модель")
      } footer: {
        Text("Список загружается автоматически из /models. ID можно ввести и вручную.")
      }

      Section {
        TextEditor(text: $systemPrompt)
          .frame(minHeight: 90)
          .font(.body.monospaced())
      } header: {
        Text("Системный промпт")
      }

      Section("Генерация") {
        VStack(alignment: .leading) {
          HStack {
            Text("Температура")
            Spacer()
            Text(temperature.formatted(.number.precision(.fractionLength(1))))
              .foregroundStyle(.secondary)
          }
          Slider(value: $temperature, in: 0...2, step: 0.1)
        }
        Stepper(value: $maxTokens, in: 256...16384, step: 256) {
          LabeledContent("Макс. токенов", value: "\(maxTokens)")
        }
      }

      Section {
        Toggle("Пиннинг сертификатов", isOn: $pinningEnabled)
        if pinningEnabled {
          TextField("sha256/… или spki:…, по одному в строке", text: $pinningHashes, axis: .vertical)
            .font(.footnote.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
      } header: {
        Text("Безопасность соединения")
      } footer: {
        Text("Закрепите отпечаток сертификата (sha256/) или публичного ключа (spki:). Оставьте пустым для стандартной проверки системы.")
      }

      Section("Транскрипция речи") {
        Picker("Провайдер", selection: $speechProvider) {
          ForEach(SpeechProvider.allCases) { provider in
            Text(provider.displayName).tag(provider)
          }
        }
        TextField("Модель транскрипции", text: $speechModel)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        TextField("URL транскрипции (необязательно)", text: $speechBaseURL)
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
      }

      Section {
        Button("Проверить соединение") {
          runConnectionTest()
        }
        .disabled(testState == .running)

        switch testState {
        case .idle:
          EmptyView()
        case .running:
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Проверка соединения…").foregroundStyle(.secondary)
          }
        case .success(let reply):
          Label(reply, systemImage: "checkmark.circle.fill")
            .foregroundStyle(VektorTheme.success)
            .font(.footnote)
        case .failure(let message):
          Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(VektorTheme.danger)
            .font(.footnote)
        }
      }

      if let saveError {
        Section {
          Text(saveError)
            .foregroundStyle(VektorTheme.danger)
            .font(.footnote)
        }
      }

      if let existing {
        Section {
          Button("Дублировать шлюз") {
            app.settings.duplicate(existing)
            dismiss()
          }
          Button("Удалить шлюз", role: .destructive) {
            app.removeGateway(existing)
            dismiss()
          }
        }
      }
    }
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle(isEditing ? "Редактировать шлюз" : "Новый шлюз")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("Отмена") { dismiss() }
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Сохранить") { save() }
          .disabled(!canSave)
      }
    }
    .onAppear(perform: load)
    .task(id: modelFetchKey) {
      await fetchModels()
    }
  }

  // MARK: - Loading and saving

  private func load() {
    guard let existing else {
      applyPresetDefaults(.openAICompatible)
      return
    }
    name = existing.name
    preset = existing.preset
    baseURL = existing.baseURL.absoluteString
    model = existing.model
    systemPrompt = existing.systemPrompt
    temperature = existing.temperature
    maxTokens = existing.maxTokens
    pinningEnabled = existing.requiresCertificatePinning
    pinningHashes = existing.pinnedCertificateHashes.joined(separator: "\n")
    syncToWatch = existing.syncToWatch
    speechProvider = existing.speechProvider
    speechModel = existing.speechModel
    speechBaseURL = existing.speechBaseURL?.absoluteString ?? ""
    token = app.settings.token(for: existing) ?? ""
  }

  private func applyPresetDefaults(_ preset: GatewayPreset) {
    if name.isEmpty || name == GatewayPreset.openAICompatible.displayName {
      name = preset.displayName
    }
    if baseURL.isEmpty || GatewayPreset.allCases.contains(where: { $0.defaultBaseURL == baseURL }) {
      baseURL = preset.defaultBaseURL
    }
    if model.isEmpty || GatewayPreset.allCases.contains(where: { $0.defaultChatModel == model }) {
      model = preset.defaultChatModel
    }
    speechModel = preset.defaultSpeechModel
    if systemPrompt.isEmpty {
      systemPrompt = "You are Vektor, a concise assistant. Answer in Markdown. Use LaTeX between $…$ or $$…$$ for formulas."
    }
  }

  private func currentGateway() -> GatewayConfig? {
    let trimmedURL = baseURL.trimmingCharacters(in: .whitespaces)
    guard let url = URL(string: trimmedURL) else { return nil }
    let pinning = PinningConfiguration.fromUserInput(pinningHashes)
    return GatewayConfig(
      id: existing?.id ?? UUID(),
      name: name.trimmingCharacters(in: .whitespaces),
      preset: preset,
      baseURL: url,
      model: model.trimmingCharacters(in: .whitespaces),
      keychainAccount: existing?.keychainAccount ?? "gateway-\(UUID().uuidString.prefix(8))",
      systemPrompt: systemPrompt,
      temperature: temperature,
      maxTokens: maxTokens,
      requiresCertificatePinning: pinningEnabled,
      pinnedCertificateHashes: pinningEnabled
        ? (Array(pinning.pinnedCertificateSHA256) + pinning.pinnedPublicKeySHA256.map { "spki:" + $0 })
        : [],
      speechProvider: speechProvider,
      speechModel: speechModel,
      speechBaseURL: URL(string: speechBaseURL.trimmingCharacters(in: .whitespaces)),
      syncToWatch: syncToWatch
    )
  }

  private func save() {
    guard let gateway = currentGateway() else {
      saveError = "Некорректный Base URL."
      return
    }
    do {
      if token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, existing == nil {
        saveError = "Введите Bearer-токен для этого шлюза."
        return
      }
      try app.settings.upsert(gateway, token: token)
      app.publishSettingsToWatch(force: true)
      dismiss()
    } catch {
      saveError = error.localizedDescription
    }
  }

  @MainActor
  private func fetchModels(force: Bool = false) async {
    let trimmedURL = baseURL.trimmingCharacters(in: .whitespaces)
    let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)

    guard let url = URL(string: trimmedURL), url.scheme != nil else {
      if force { modelsError = "Некорректный Base URL." }
      return
    }
    guard !trimmedToken.isEmpty else {
      if force { modelsError = "Сначала введите Bearer-токен." }
      return
    }

    if !force {
      try? await Task.sleep(nanoseconds: 600_000_000)
      guard !Task.isCancelled else { return }
    }

    guard let gateway = currentGateway() else { return }

    isLoadingModels = true
    modelsError = nil
    defer { isLoadingModels = false }

    let pinning = gateway.requiresCertificatePinning
      ? PinningConfiguration.fromUserInput(pinningHashes)
      : nil
    let client = ChatCompletionClient(
      pinning: pinning,
      timeouts: .init(firstByte: 20, resource: 60)
    )
    do {
      let ids = try await client.listModels(gateway: gateway, token: trimmedToken)
      guard !Task.isCancelled else {
        client.invalidate()
        return
      }
      if ids.isEmpty {
        modelsError = "Шлюз вернул пустой список моделей."
      } else {
        availableModels = ids
        if model.trimmingCharacters(in: .whitespaces).isEmpty {
          model = ids[0]
        }
      }
    } catch {
      if !Task.isCancelled {
        modelsError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      }
    }
    client.invalidate()
  }

  private func runConnectionTest() {
    guard let gateway = currentGateway() else {
      testState = .failure("Некорректный Base URL.")
      return
    }
    let secret = token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? (app.settings.token(for: gateway) ?? "")
      : token
    guard !secret.isEmpty else {
      testState = .failure("Сначала введите токен.")
      return
    }

    testState = .running
    Task {
      let pinning = gateway.requiresCertificatePinning
        ? PinningConfiguration.fromUserInput(pinningHashes)
        : nil
      let client = ChatCompletionClient(pinning: pinning, timeouts: .init(firstByte: 60, resource: 180))
      do {
        let answer = try await client.sendOnce(
          gateway: gateway,
          token: secret,
          messages: [ChatMessage(role: .user, text: "Ответь одним словом: готов")]
        )
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        testState = .success(trimmed.isEmpty ? "Подключено." : "Подключено: \(String(trimmed.prefix(60)))")
      } catch {
        testState = .failure((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
      }
      client.invalidate()
    }
  }
}
