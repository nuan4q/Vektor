import SwiftUI
import VektorCore

/// Tavily web search configuration (API key in Keychain, default toggle, connection test).
struct SearchSettingsView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.vektorAccent) private var accent

  @State private var apiKeyDraft: String = ""
  @State private var isTesting = false
  @State private var statusText: String?
  @State private var statusIsError = false

  var body: some View {
    List {
      Section {
        Toggle("Поиск в интернете", isOn: $settings.webSearchEnabled)
        SecureField("API-ключ Tavily (tvly-…)", text: $apiKeyDraft)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()

        Button("Сохранить ключ") {
          saveKey()
        }
        .foregroundStyle(accent)

        Button {
          testSearch()
        } label: {
          HStack {
            Text("Проверить поиск Tavily")
            Spacer()
            if isTesting {
              ProgressView().controlSize(.small)
            }
          }
        }
        .disabled(isTesting)

        if let statusText {
          Text(statusText)
            .font(VektorTypography.caption)
            .foregroundStyle(statusIsError ? VektorTheme.danger : VektorTheme.success)
        }
      } header: {
        VKSectionHeader("Tavily Search")
      } footer: {
        Text("Ключ хранится в Keychain. Когда включён доступ с Apple Watch, ключ передаётся на часы, чтобы они тоже могли искать в сети. Бесплатный тариф Tavily даёт 1000 запросов в месяц.")
      }
      .listRowBackground(VektorTheme.surface)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Поиск в интернете")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      apiKeyDraft = app.settings.tavilyAPIKey() ?? ""
    }
  }

  private func saveKey() {
    do {
      try app.settings.saveTavilyAPIKey(apiKeyDraft)
      app.publishSettingsToWatch(force: true)
      statusIsError = false
      statusText = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? "Ключ удалён."
        : "Ключ Tavily сохранён."
    } catch {
      statusIsError = true
      statusText = error.localizedDescription
    }
  }

  private func testSearch() {
    let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else {
      statusIsError = true
      statusText = "Сначала введите API-ключ Tavily."
      return
    }
    isTesting = true
    statusText = nil
    Task {
      defer { isTesting = false }
      do {
        let result = try await TavilySearchClient().search(query: "Swift programming language", apiKey: key, maxResults: 2)
        statusIsError = false
        statusText = "✓ Найдено источников: \(result.sources.count) (\(result.sources.map(\.domain).joined(separator: ", ")))"
      } catch {
        statusIsError = true
        statusText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      }
    }
  }
}
