import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import VektorCore

struct DataSettingsView: View {
  @Environment(\.modelContext) private var context
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var settings: SettingsStore
  @Query private var conversations: [ConversationRecord]

  @State private var showsImporter = false
  @State private var showsDeleteAllConfirm = false
  @State private var statusMessage: String?
  @State private var exportJSONURL: URL?
  @State private var exportMarkdownURL: URL?

  private var totalMessages: Int {
    conversations.reduce(0) { $0 + $1.messages.count }
  }

  private var storeSizeDescription: String {
    guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      return "—"
    }
    let storeURL = appSupport.appendingPathComponent("default.store")
    let walURL = appSupport.appendingPathComponent("default.store-wal")
    let size1 = (try? storeURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    let size2 = (try? walURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    let total = Int64(size1 + size2)
    guard total > 0 else { return "—" }
    return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
  }

  var body: some View {
    List {
      Section {
        LabeledContent("Чатов", value: "\(conversations.count)")
        LabeledContent("Сообщений", value: "\(totalMessages)")
        LabeledContent("Размер базы", value: storeSizeDescription)
      } header: {
        VKSectionHeader("Хранилище")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        Picker("Автоудаление старых чатов", selection: $settings.autoDeleteDays) {
          Text("Выключено").tag(0)
          Text("Старше 30 дней").tag(30)
          Text("Старше 90 дней").tag(90)
          Text("Старше 365 дней").tag(365)
        }
      } header: {
        VKSectionHeader("Очистка")
      } footer: {
        Text("Закреплённые чаты никогда не удаляются автоматически.")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        if let jsonURL = exportJSONURL {
          ShareLink(item: jsonURL) {
            Label("Поделиться резервной копией (JSON)", systemImage: "square.and.arrow.up")
          }
        } else {
          Button {
            prepareJSONExport()
          } label: {
            Label("Экспортировать все чаты (JSON)", systemImage: "arrow.up.doc")
          }
        }

        if let mdURL = exportMarkdownURL {
          ShareLink(item: mdURL) {
            Label("Поделиться чатами (Markdown)", systemImage: "square.and.arrow.up")
          }
        } else {
          Button {
            prepareMarkdownExport()
          } label: {
            Label("Экспортировать все чаты (Markdown)", systemImage: "doc.plaintext")
          }
        }

        Button {
          showsImporter = true
        } label: {
          Label("Импортировать из JSON", systemImage: "arrow.down.doc")
        }

        if let statusMessage {
          Text(statusMessage)
            .font(VektorTypography.caption)
            .foregroundStyle(VektorTheme.textSecondary)
        }
      } header: {
        VKSectionHeader("Экспорт и импорт")
      }
      .listRowBackground(VektorTheme.surface)

      Section {
        Button("Удалить все чаты", role: .destructive) {
          showsDeleteAllConfirm = true
        }
        .disabled(conversations.isEmpty)
      }
      .listRowBackground(VektorTheme.surface)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Данные")
    .navigationBarTitleDisplayMode(.inline)
    .fileImporter(
      isPresented: $showsImporter,
      allowedContentTypes: [.json],
      allowsMultipleSelection: false
    ) { result in
      handleImport(result)
    }
    .confirmationDialog(
      "Удалить все чаты?",
      isPresented: $showsDeleteAllConfirm,
      titleVisibility: .visible
    ) {
      Button("Удалить все", role: .destructive) {
        ChatRepository(context: context).deleteAllConversations()
        app.shareDeletedAllConversations()
        app.shareIndex()
        statusMessage = "Все чаты удалены."
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text("История будет удалена с iPhone и Apple Watch. Это действие нельзя отменить.")
    }
  }

  private func prepareJSONExport() {
    do {
      let data = try ChatRepository(context: context).exportAllJSON()
      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("vektor-backup-\(Int(Date().timeIntervalSince1970)).json")
      try data.write(to: url, options: .atomic)
      exportJSONURL = url
      statusMessage = "Резервная копия готова — нажмите «Поделиться»."
    } catch {
      statusMessage = "Ошибка экспорта: \(error.localizedDescription)"
    }
  }

  private func prepareMarkdownExport() {
    do {
      let markdown = ChatRepository(context: context).exportAllMarkdown()
      let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("vektor-chats-\(Int(Date().timeIntervalSince1970)).md")
      try markdown.write(to: url, atomically: true, encoding: .utf8)
      exportMarkdownURL = url
      statusMessage = "Файл Markdown готов — нажмите «Поделиться»."
    } catch {
      statusMessage = "Ошибка экспорта: \(error.localizedDescription)"
    }
  }

  private func handleImport(_ result: Result<[URL], Error>) {
    switch result {
    case .success(let urls):
      guard let url = urls.first else { return }
      let accessed = url.startAccessingSecurityScopedResource()
      defer { if accessed { url.stopAccessingSecurityScopedResource() } }
      do {
        let data = try Data(contentsOf: url)
        let count = try ChatRepository(context: context).importJSON(data)
        app.shareIndex()
        statusMessage = "Импортировано чатов: \(count)."
      } catch {
        statusMessage = "Ошибка импорта: \(error.localizedDescription)"
      }
    case .failure(let error):
      statusMessage = error.localizedDescription
    }
  }
}
