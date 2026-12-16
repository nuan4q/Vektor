import SwiftUI
import VektorCore

/// Minimalist watch settings: synced accent swatches, lag-free `А− / А+` text size control
/// with live preview, serif toggle, voice/AOD preferences, sync status, and chat management.
struct WatchSettingsView: View {
  @EnvironmentObject private var app: WatchAppModel
  @EnvironmentObject private var store: WatchStore
  @Environment(\.vektorAccent) private var accent
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dismiss) private var dismiss

  @State private var confirmDeleteAll = false

  private func prefBinding<Value>(_ keyPath: WritableKeyPath<WatchPreferences, Value>) -> Binding<Value> {
    Binding(
      get: { store.preferences[keyPath: keyPath] },
      set: { newValue in store.updatePreferences { $0[keyPath: keyPath] = newValue } }
    )
  }

  private static let locales: [(id: String, title: String)] = [
    ("ru-RU", "Русский"),
    ("en-US", "English"),
    ("uk-UA", "Українська"),
    ("de-DE", "Deutsch"),
  ]

  private var previewFontSize: CGFloat {
    let clamped = min(3, max(-2, store.preferences.textSizeStep))
    let sizes: [CGFloat] = [12, 13.5, 15, 17, 19, 21]
    return sizes[clamped + 2]
  }

  private var textStepLabel: String {
    let step = store.preferences.textSizeStep
    if step == 0 { return "Обычный" }
    return step > 0 ? "+\(step)" : "\(step)"
  }

  var body: some View {
    NavigationStack {
      List {
        Section("Шлюз и модель") {
          NavigationLink {
            WatchModelPickerView(embedded: true)
              .environmentObject(store)
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(store.activeGateway?.name ?? "Не выбран")
                .font(.footnote.weight(.semibold))
              Text(store.activeGateway?.model ?? "Откройте Vektor на iPhone")
                .font(.caption2)
                .foregroundStyle(VektorTheme.textSecondary)
                .lineLimit(1)
            }
          }
        }

        Section("Оформление") {
          // Compact lag-free text size control (replaces watchOS's oversized Stepper).
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("Размер текста")
                .font(.footnote)
              Spacer(minLength: 4)
              Text(textStepLabel)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(VektorTheme.textSecondary)
                .contentTransition(.numericText())
            }

            HStack(spacing: 8) {
              Button {
                let next = max(-2, store.preferences.textSizeStep - 1)
                withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
                  store.updatePreferences { $0.textSizeStep = next }
                }
              } label: {
                Text("А−")
                  .font(.footnote.weight(.semibold))
                  .foregroundStyle(store.preferences.textSizeStep <= -2 ? VektorTheme.textSecondary : .white)
                  .frame(maxWidth: .infinity, minHeight: 32)
                  .background(VektorTheme.surfaceSecondary, in: Capsule())
              }
              .buttonStyle(.plain)
              .disabled(store.preferences.textSizeStep <= -2)

              Button {
                let next = min(3, store.preferences.textSizeStep + 1)
                withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
                  store.updatePreferences { $0.textSizeStep = next }
                }
              } label: {
                Text("А+")
                  .font(.footnote.weight(.semibold))
                  .foregroundStyle(store.preferences.textSizeStep >= 3 ? VektorTheme.textSecondary : .white)
                  .frame(maxWidth: .infinity, minHeight: 32)
                  .background(VektorTheme.surfaceSecondary, in: Capsule())
              }
              .buttonStyle(.plain)
              .disabled(store.preferences.textSizeStep >= 3)
            }

            Text("Пример ответа модели")
              .font(.system(size: previewFontSize, design: store.preferences.useSerifForAnswers ? .serif : .default))
              .foregroundStyle(VektorTheme.textPrimary)
              .lineLimit(2)
              .padding(.top, 2)
              .animation(VektorTheme.snappySpring(reduceMotion: reduceMotion), value: store.preferences.textSizeStep)
          }
          .padding(.vertical, 2)

          // Synced accent color selector.
          VStack(alignment: .leading, spacing: 6) {
            Text("Акцент")
              .font(.footnote)
            HStack(spacing: 6) {
              ForEach(VektorAccentPreset.allCases) { preset in
                let selected = store.preferences.accentPresetRaw == preset.rawValue
                Button {
                  withAnimation(VektorTheme.snappySpring(reduceMotion: reduceMotion)) {
                    store.updatePreferences { $0.accentPresetRaw = preset.rawValue }
                  }
                } label: {
                  ZStack {
                    Circle()
                      .fill(preset.color)
                      .frame(width: 24, height: 24)
                    if selected {
                      Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                    }
                  }
                  .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preset.displayName)
                .accessibilityAddTraits(selected ? .isSelected : [])
              }
            }
          }
          .padding(.vertical, 2)

          Toggle("Шрифт с засечками", isOn: prefBinding(\.useSerifForAnswers))
        }

        Section("Ввод и отклик") {
          Toggle("Краткий ответ на часах", isOn: prefBinding(\.conciseWatchAnswers))

          Toggle("Поиск в сети (Tavily)", isOn: prefBinding(\.webSearchEnabled))
            .disabled(!store.hasTavilyAPIKey)

          Picker(
            "Пресет",
            selection: Binding(
              get: { store.preferences.activePresetID ?? store.presets.first?.id ?? UUID() },
              set: { val in store.updatePreferences { $0.activePresetID = val } }
            )
          ) {
            ForEach(store.presets) { preset in
              Text(preset.name).tag(preset.id)
            }
          }

          Toggle("Вибрация по завершении", isOn: prefBinding(\.hapticsEnabled))

          Toggle("Автоотправка речи", isOn: prefBinding(\.autoSendAfterDictation))

          Picker("Язык диктовки", selection: prefBinding(\.dictationLocale)) {
            ForEach(Self.locales, id: \.id) { locale in
              Text(locale.title).tag(locale.id)
            }
          }

          Toggle("AOD: последний ответ", isOn: prefBinding(\.aodLastAnswerOnly))
        }

        Section("Синхронизация") {
          LabeledContent("iPhone", value: app.reachable ? "Рядом" : "Недоступен")
          if let synced = store.lastSyncedAt {
            LabeledContent("Обновлено", value: synced.formatted(date: .omitted, time: .shortened))
          }
          Button("Обновить сейчас") {
            app.sync.requestRefresh()
          }
        }

        Section("Чаты") {
          if store.conversations.isEmpty {
            Text("Нет чатов")
              .foregroundStyle(VektorTheme.textSecondary)
          } else {
            ForEach(store.conversations) { conversation in
              HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                  Text(conversation.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                  Text(conversation.updatedAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2)
                    .foregroundStyle(VektorTheme.textSecondary)
                }
                Spacer(minLength: 4)
                Button(role: .destructive) {
                  store.deleteConversation(conversation.id)
                } label: {
                  Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Удалить \(conversation.title)")
              }
            }
          }

          Button(role: .destructive) {
            confirmDeleteAll = true
          } label: {
            Label("Удалить все чаты", systemImage: "trash")
          }
          .disabled(store.conversations.isEmpty)
        }

        Section("О приложении") {
          LabeledContent("Приложение", value: "Vektor")
          LabeledContent("Чатов", value: "\(store.conversations.count)")
        }
      }
      .navigationTitle("Настройки")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Готово") { dismiss() }
        }
      }
      .confirmationDialog(
        "Удалить все чаты?",
        isPresented: $confirmDeleteAll,
        titleVisibility: .visible
      ) {
        Button("Удалить все", role: .destructive) {
          store.deleteAllConversations()
        }
        Button("Отмена", role: .cancel) {}
      } message: {
        Text("Чаты будут удалены на часах и iPhone.")
      }
      .containerBackground(for: .navigation) { Color.black }
    }
  }
}

