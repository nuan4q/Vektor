import SwiftUI
import VektorCore

struct ChatSettingsView: View {
  @EnvironmentObject private var settings: SettingsStore

  var body: some View {
    List {
      Section {
        Toggle("Отправка по Enter", isOn: $settings.sendOnReturn)
        Toggle("Автопрокрутка при ответе", isOn: $settings.autoScrollEnabled)
        Toggle("Тактильный отклик", isOn: $settings.hapticsEnabled)
        Toggle("Автозаголовок чата моделью", isOn: $settings.autoTitleChats)
        Toggle("Подсказки продолжения", isOn: $settings.followUpSuggestionsEnabled)
        Toggle("Показывать счётчик токенов", isOn: $settings.showTokenCounter)
        Toggle("Подтверждать удаление чатов", isOn: $settings.confirmDelete)
      } header: {
        VKSectionHeader("Поведение")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        Picker("Бюджет контекста", selection: $settings.contextTokenLimit) {
          Text("8 000 токенов").tag(8_000)
          Text("16 000 токенов").tag(16_000)
          Text("32 000 токенов").tag(32_000)
          Text("64 000 токенов").tag(64_000)
          Text("128 000 токенов").tag(128_000)
          Text("256 000 токенов").tag(256_000)
          Text("512 000 токенов").tag(512_000)
          Text("1 000 000 токенов").tag(1_000_000)
          Text("Без лимита").tag(0)
        }
      } header: {
        VKSectionHeader("Контекст")
      } footer: {
        Text("Vektor отправляет самые свежие сообщения, которые помещаются в бюджет. В режиме «Без лимита» отправляется вся история чата без обрезки.")
      }
      .listRowBackground(VektorTheme.surface)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Чат")
    .navigationBarTitleDisplayMode(.inline)
  }
}
