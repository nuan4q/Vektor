import SwiftUI
import UIKit
import VektorCore

/// Editorial Warm Settings hub: clean list routing to focused sub-screens.
struct SettingsScreen: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.vektorAccent) private var accent
  @ObservedObject private var reminder = UpdateReminder.shared

  var body: some View {
    List {
      Section {
        NavigationLink {
          GatewaysSettingsView()
        } label: {
          SettingsCategoryRow(
            title: "Шлюзы и модели",
            subtitle: settings.activeGateway?.name ?? "Не настроен",
            systemImage: "server.rack"
          )
        }

        NavigationLink {
          PresetsSettingsView()
        } label: {
          SettingsCategoryRow(
            title: "Пресеты и персоны",
            subtitle: settings.activePreset?.name ?? "Обычный",
            systemImage: "theatermasks"
          )
        }

        NavigationLink {
          SlashPromptsSettingsView()
        } label: {
          SettingsCategoryRow(
            title: "Быстрые команды (/)",
            subtitle: "\(settings.slashPrompts.count) команд",
            systemImage: "command"
          )
        }

        NavigationLink {
          SearchSettingsView()
        } label: {
          SettingsCategoryRow(
            title: "Поиск в интернете",
            subtitle: settings.hasTavilyAPIKey ? (settings.webSearchEnabled ? "Tavily включён" : "Tavily настроен") : "Tavily не настроен",
            systemImage: "globe"
          )
        }

        NavigationLink {
          AppearanceSettingsView()
        } label: {
          SettingsCategoryRow(
            title: "Оформление",
            subtitle: "\(settings.themeMode.title) · \(VektorAccentPreset.from(rawValue: settings.accentPresetRaw).displayName)",
            systemImage: "paintbrush"
          )
        }

        NavigationLink {
          ChatSettingsView()
        } label: {
          SettingsCategoryRow(
            title: "Чат",
            subtitle: "Контекст: \(settings.contextLimitDisplay)",
            systemImage: "text.bubble"
          )
        }

        NavigationLink {
          VoiceSettingsView()
        } label: {
          SettingsCategoryRow(
            title: "Голос и речь",
            subtitle: settings.dictationLocale,
            systemImage: "waveform"
          )
        }

        NavigationLink {
          DataSettingsView()
        } label: {
          SettingsCategoryRow(
            title: "Данные",
            subtitle: "Экспорт, импорт и хранение",
            systemImage: "externaldrive"
          )
        }

        NavigationLink {
          WatchBridgeSettingsView()
        } label: {
          SettingsCategoryRow(
            title: "Apple Watch",
            subtitle: app.watchReachable ? "Подключены" : (settings.watchAccessEnabled ? "Доступ включён" : "Выключено"),
            systemImage: "applewatch"
          )
        }
      } header: {
        VKSectionHeader("Основные")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        LabeledContent(
          "Обновить через",
          value: reminder.daysRemaining == 0 ? "Истёк" : "\(reminder.daysRemaining) дн."
        )
        Toggle(
          "Напоминать об обновлении",
          isOn: Binding(
            get: { reminder.isEnabled },
            set: { enabled in Task { await reminder.setEnabled(enabled) } }
          )
        )
        Button("Начать новый 7-дневный цикл") {
          reminder.renew()
        }
        if reminder.authorizationStatus == .denied {
          Text("Уведомления для Vektor отключены. Включите их в настройках iOS, чтобы получать напоминания.")
            .font(VektorTypography.caption)
            .foregroundStyle(VektorTheme.textSecondary)
          Button("Открыть настройки уведомлений") {
            guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
            UIApplication.shared.open(url)
          }
        }
      } header: {
        VKSectionHeader("Sideload")
      } footer: {
        Text("Бесплатная подпись действует 7 дней. Vektor присылает напоминание за день до истечения и в последний день.")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        LabeledContent("Версия", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
        LabeledContent("Рендерер", value: "Native Markdown + SwiftUIMath")
      } header: {
        VKSectionHeader("О приложении")
      }
      .listRowBackground(VektorTheme.surface)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Настройки")
    .navigationBarTitleDisplayMode(.large)
    .task {
      reminder.refresh()
    }
  }
}

private struct SettingsCategoryRow: View {
  let title: String
  let subtitle: String
  let systemImage: String

  @Environment(\.vektorAccent) private var accent

  var body: some View {
    HStack(spacing: VektorTheme.Spacing.m) {
      Image(systemName: systemImage)
        .font(.body.weight(.medium))
        .foregroundStyle(accent)
        .frame(width: 28)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(VektorTypography.body)
          .foregroundStyle(VektorTheme.textPrimary)
        Text(subtitle)
          .font(VektorTypography.caption)
          .foregroundStyle(VektorTheme.textSecondary)
          .lineLimit(1)
      }
    }
    .padding(.vertical, 2)
  }
}

/// Gateways management screen with preset icons, duplicate, inline test, and add/edit sheets.
struct GatewaysSettingsView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.vektorAccent) private var accent
  @State private var editingGateway: GatewayConfig?
  @State private var showsNewGateway = false
  @State private var testingGatewayID: UUID?
  @State private var testFeedback: [UUID: String] = [:]

  var body: some View {
    List {
      Section {
        ForEach(settings.gateways) { gateway in
          VStack(alignment: .leading, spacing: 6) {
            Button {
              editingGateway = gateway
            } label: {
              GatewayRow(
                gateway: gateway,
                isActive: settings.activeGateway?.id == gateway.id,
                hasToken: settings.hasToken(for: gateway),
                isTesting: testingGatewayID == gateway.id
              )
            }
            .buttonStyle(.plain)

            if let feedback = testFeedback[gateway.id] {
              Text(feedback)
                .font(VektorTypography.caption)
                .foregroundStyle(feedback.hasPrefix("✓") ? VektorTheme.success : VektorTheme.danger)
            }
          }
          .contextMenu {
            Button {
              settings.setActive(gateway.id)
            } label: {
              Label("Сделать активным", systemImage: "checkmark.circle")
            }
            Button {
              runQuickTest(for: gateway)
            } label: {
              Label("Проверить соединение", systemImage: "bolt")
            }
            Button {
              settings.duplicate(gateway)
            } label: {
              Label("Дублировать", systemImage: "plus.square.on.square")
            }
            Divider()
            Button(role: .destructive) {
              app.removeGateway(gateway)
            } label: {
              Label("Удалить", systemImage: "trash")
            }
          }
        }
        .onDelete { offsets in
          for index in offsets {
            app.removeGateway(settings.gateways[index])
          }
        }

        Button {
          showsNewGateway = true
        } label: {
          Label("Добавить шлюз", systemImage: "plus.circle")
            .foregroundStyle(accent)
        }
      } header: {
        VKSectionHeader("Шлюзы")
      } footer: {
        Text("Токены хранятся в Keychain и передаются только в заголовке Authorization выбранного шлюза.")
      }
      .listRowBackground(VektorTheme.surface)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Шлюзы и модели")
    .navigationBarTitleDisplayMode(.inline)
    .sheet(item: $editingGateway) { gateway in
      NavigationStack {
        GatewayEditorView(existing: gateway)
      }
    }
    .sheet(isPresented: $showsNewGateway) {
      NavigationStack {
        GatewayEditorView(existing: nil)
      }
    }
  }

  private func runQuickTest(for gateway: GatewayConfig) {
    guard let token = app.settings.token(for: gateway), !token.isEmpty else {
      testFeedback[gateway.id] = "Нет токена для этого шлюза"
      return
    }
    testingGatewayID = gateway.id
    testFeedback[gateway.id] = nil
    Task {
      let pinning = gateway.requiresCertificatePinning
        ? PinningConfiguration.fromUserInput(gateway.pinnedCertificateHashes.joined(separator: "\n"))
        : nil
      let client = ChatCompletionClient(pinning: pinning, timeouts: .init(firstByte: 30, resource: 60))
      defer {
        client.invalidate()
        if testingGatewayID == gateway.id { testingGatewayID = nil }
      }
      do {
        let reply = try await client.sendOnce(
          gateway: gateway,
          token: token,
          messages: [ChatMessage(role: .user, text: "Ответь одним словом: готов")]
        )
        testFeedback[gateway.id] = "✓ Подключено: \(String(reply.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)))"
      } catch {
        testFeedback[gateway.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      }
    }
  }
}

private struct GatewayRow: View {
  let gateway: GatewayConfig
  let isActive: Bool
  let hasToken: Bool
  let isTesting: Bool

  @Environment(\.vektorAccent) private var accent

  private var presetIcon: String {
    switch gateway.preset {
    case .openAI, .openAICompatible: return "sparkles"
    case .mistral: return "wind"
    case .groq: return "bolt.fill"
    case .custom: return "server.rack"
    }
  }

  var body: some View {
    HStack(spacing: VektorTheme.Spacing.m) {
      Image(systemName: hasToken ? presetIcon : "key.slash")
        .foregroundStyle(hasToken ? accent : VektorTheme.textSecondary)
        .frame(width: 28)

      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(gateway.name)
            .font(VektorTypography.rowTitle)
            .foregroundStyle(VektorTheme.textPrimary)
          if isActive {
            Text("Активный")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(accent)
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(accent.opacity(0.14), in: Capsule())
          }
        }
        Text(gateway.model)
          .font(VektorTypography.caption)
          .foregroundStyle(VektorTheme.textSecondary)
      }

      Spacer(minLength: 0)

      if isTesting {
        ProgressView().controlSize(.small)
      } else {
        if gateway.requiresCertificatePinning {
          Image(systemName: "lock.shield")
            .foregroundStyle(VektorTheme.textSecondary)
            .accessibilityLabel("Пиннинг сертификатов включён")
        }
        Image(systemName: "chevron.right")
          .font(.caption)
          .foregroundStyle(VektorTheme.textSecondary.opacity(0.6))
      }
    }
    .contentShape(Rectangle())
  }
}
