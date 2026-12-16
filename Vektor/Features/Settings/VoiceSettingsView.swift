import AVFoundation
import SwiftUI
import VektorCore

struct VoiceSettingsView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var settings: SettingsStore

  private static let supportedLocales: [(id: String, title: String)] = [
    ("ru-RU", "Русский (ru-RU)"),
    ("en-US", "English (en-US)"),
    ("en-GB", "English UK (en-GB)"),
    ("uk-UA", "Українська (uk-UA)"),
    ("de-DE", "Deutsch (de-DE)"),
    ("fr-FR", "Français (fr-FR)"),
    ("es-ES", "Español (es-ES)"),
  ]

  private var availableVoices: [AVSpeechSynthesisVoice] {
    let prefix = String(settings.dictationLocale.prefix(2)).lowercased()
    return AVSpeechSynthesisVoice.speechVoices()
      .filter { $0.language.lowercased().hasPrefix(prefix) }
      .sorted { $0.name < $1.name }
  }

  var body: some View {
    List {
      Section {
        Picker("Язык диктовки", selection: $settings.dictationLocale) {
          ForEach(Self.supportedLocales, id: \.id) { locale in
            Text(locale.title).tag(locale.id)
          }
        }
      } header: {
        VKSectionHeader("Диктовка")
      } footer: {
        Text("Используется системным распознаванием речи Apple и синхронизируется с Apple Watch.")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        Toggle("Автоматически озвучивать ответы", isOn: $settings.speakAnswersAloud)

        Picker("Голос", selection: $settings.speechVoiceIdentifier) {
          Text("Системный по умолчанию").tag("")
          ForEach(availableVoices, id: \.identifier) { voice in
            Text("\(voice.name) (\(voice.language))").tag(voice.identifier)
          }
        }

        VStack(alignment: .leading, spacing: VektorTheme.Spacing.s) {
          HStack {
            Text("Скорость речи")
            Spacer()
            Text(String(format: "%.2f×", settings.speechRate / AVSpeechUtteranceDefaultSpeechRate))
              .font(VektorTypography.mono)
              .foregroundStyle(VektorTheme.textSecondary)
          }
          Slider(
            value: $settings.speechRate,
            in: 0.3...0.65,
            step: 0.02
          )
        }

        Button {
          app.synthesizer.speak(
            "Привет! Это проверка голоса и скорости чтения в Vektor.",
            language: settings.dictationLocale,
            voiceIdentifier: settings.speechVoiceIdentifier.isEmpty ? nil : settings.speechVoiceIdentifier,
            rate: settings.speechRate
          )
        } label: {
          Label("Прослушать пример", systemImage: "speaker.wave.2")
        }
      } header: {
        VKSectionHeader("Озвучивание ответов")
      }
      .listRowBackground(VektorTheme.surface)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Голос и речь")
    .navigationBarTitleDisplayMode(.inline)
  }
}
