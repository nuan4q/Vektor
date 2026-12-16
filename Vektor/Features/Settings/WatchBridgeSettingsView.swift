import SwiftUI
import VektorCore

struct WatchBridgeSettingsView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var settings: SettingsStore
  @State private var showsRevokeConfirm = false

  var body: some View {
    List {
      Section {
        Toggle("Доступ с Apple Watch", isOn: $settings.watchAccessEnabled)
        LabeledContent(
          "Статус часов",
          value: app.watchReachable ? "Подключены" : (app.watchActivated ? "Вне зоны досягаемости" : "Недоступны")
        )
        LabeledContent("Синхронизация", value: settings.lastSyncDescription)

        Button("Отозвать токены на часах", role: .destructive) {
          showsRevokeConfirm = true
        }
      } header: {
        VKSectionHeader("Подключение")
      } footer: {
        Text("Когда доступ включён, токены выбранных шлюзов передаются на часы, чтобы они могли отвечать без iPhone.")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        ForEach(settings.gateways) { gateway in
          Toggle(isOn: Binding(
            get: { gateway.syncToWatch },
            set: { enabled in
              settings.setSyncToWatch(enabled, gatewayID: gateway.id)
              if !enabled {
                app.sync.revokeToken(gatewayID: gateway.id)
              }
              app.publishSettingsToWatch(force: true)
            }
          )) {
            VStack(alignment: .leading, spacing: 2) {
              Text(gateway.name)
                .font(VektorTypography.body)
              Text(gateway.model)
                .font(VektorTypography.caption)
                .foregroundStyle(VektorTheme.textSecondary)
            }
          }
        }
      } header: {
        VKSectionHeader("Передавать на часы")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        Toggle("Краткий ответ на часах", isOn: $settings.watchConciseAnswers)
        Toggle("Автоотправка после диктовки", isOn: $settings.watchAutoSendAfterDictation)
        Toggle("Always-On: только последний ответ", isOn: $settings.watchAODLastAnswerOnly)
      } header: {
        VKSectionHeader("Поведение на часах")
      } footer: {
        Text("«Краткий ответ на часах» добавляет в промпт просьбу отвечать максимально сжато для экрана часов. Все настройки синхронизируются в обе стороны.")
      }
      .listRowBackground(VektorTheme.surface)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Apple Watch")
    .navigationBarTitleDisplayMode(.inline)
    .confirmationDialog(
      "Отозвать все токены на часах?",
      isPresented: $showsRevokeConfirm,
      titleVisibility: .visible
    ) {
      Button("Отозвать и отключить доступ", role: .destructive) {
        app.revokeAllWatchTokens()
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text("Часы удалят сохранённые API-токены из своего Keychain.")
    }
  }
}
