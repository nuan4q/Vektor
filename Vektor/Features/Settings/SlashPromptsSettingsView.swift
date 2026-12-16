import SwiftUI
import VektorCore

/// Manage built-in and custom `/` slash-command prompt templates.
struct SlashPromptsSettingsView: View {
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.vektorAccent) private var accent

  @State private var editingPrompt: SlashPrompt?
  @State private var showsCreateSheet = false

  var body: some View {
    List {
      Section {
        ForEach(settings.slashPrompts) { item in
          HStack(spacing: VektorTheme.Spacing.m) {
            Image(systemName: item.icon)
              .font(.body)
              .foregroundStyle(accent)
              .frame(width: 26)

            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text("/\(item.command)")
                  .font(VektorTypography.mono.weight(.semibold))
                  .foregroundStyle(accent)
                Text(item.title)
                  .font(VektorTypography.rowTitle)
                  .foregroundStyle(VektorTheme.textPrimary)
                  .lineLimit(1)
              }
              Text(item.template.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(VektorTypography.caption)
                .foregroundStyle(VektorTheme.textSecondary)
                .lineLimit(2)
            }

            Spacer(minLength: 0)

            if !item.isBuiltIn {
              Button {
                editingPrompt = item
              } label: {
                Image(systemName: "pencil")
                  .font(.footnote)
                  .foregroundStyle(VektorTheme.textSecondary)
                  .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel("Редактировать команду")
            }
          }
          .swipeActions(edge: .trailing) {
            if !item.isBuiltIn {
              Button(role: .destructive) {
                settings.removeSlashPrompt(item)
              } label: {
                Label("Удалить", systemImage: "trash")
              }
            }
          }
        }

        Button {
          showsCreateSheet = true
        } label: {
          Label("Создать свою команду", systemImage: "plus.circle")
            .foregroundStyle(accent)
        }
      } header: {
        VKSectionHeader("Команды в поле ввода")
      } footer: {
        Text("Наберите «/» в начале сообщения, чтобы быстро вставить шаблон промпта.")
      }
      .listRowBackground(VektorTheme.surface)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Быстрые команды")
    .navigationBarTitleDisplayMode(.inline)
    .sheet(isPresented: $showsCreateSheet) {
      NavigationStack {
        SlashPromptEditorSheet(existing: nil)
      }
    }
    .sheet(item: $editingPrompt) { item in
      NavigationStack {
        SlashPromptEditorSheet(existing: item)
      }
    }
  }
}

private struct SlashPromptEditorSheet: View {
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.dismiss) private var dismiss

  let existing: SlashPrompt?

  @State private var command: String = ""
  @State private var title: String = ""
  @State private var template: String = ""

  private var canSave: Bool {
    !command.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "").isEmpty
      && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    Form {
      Section("Команда") {
        HStack(spacing: 4) {
          Text("/")
            .font(VektorTypography.mono.weight(.bold))
            .foregroundStyle(VektorTheme.textSecondary)
          TextField("например: ревью", text: $command)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
        TextField("Короткое название", text: $title)
      }

      Section {
        TextEditor(text: $template)
          .frame(minHeight: 120)
          .font(VektorTypography.body)
      } header: {
        Text("Текст шаблона")
      } footer: {
        Text("Этот текст будет вставлен в поле ввода при выборе команды.")
      }

      if let existing, !existing.isBuiltIn {
        Section {
          Button("Удалить команду", role: .destructive) {
            settings.removeSlashPrompt(existing)
            dismiss()
          }
        }
      }
    }
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle(existing == nil ? "Новая команда" : "Редактировать")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("Отмена") { dismiss() }
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Сохранить") {
          let prompt = SlashPrompt(
            id: existing?.id ?? UUID(),
            command: command,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            template: template,
            icon: "command",
            isBuiltIn: false
          )
          settings.upsertSlashPrompt(prompt)
          dismiss()
        }
        .disabled(!canSave)
      }
    }
    .onAppear {
      if let existing {
        command = existing.command
        title = existing.title
        template = existing.template
      }
    }
  }
}
