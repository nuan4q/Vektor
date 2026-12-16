import SwiftUI
import VektorCore

/// Manage built-in and user-created assistant presets (system prompts + SF Symbol icons).
struct PresetsSettingsView: View {
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.vektorAccent) private var accent

  @State private var editingPreset: AssistantPreset?
  @State private var showsCreateSheet = false

  var body: some View {
    List {
      Section {
        ForEach(settings.presets) { preset in
          HStack(spacing: VektorTheme.Spacing.m) {
            Button {
              settings.activePresetID = preset.id
            } label: {
              HStack(spacing: VektorTheme.Spacing.m) {
                Image(systemName: preset.icon)
                  .font(.body)
                  .foregroundStyle(accent)
                  .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                  Text(preset.name)
                    .font(VektorTypography.rowTitle)
                    .foregroundStyle(VektorTheme.textPrimary)
                  if !preset.systemPrompt.isEmpty {
                    Text(preset.systemPrompt)
                      .font(VektorTypography.caption)
                      .foregroundStyle(VektorTheme.textSecondary)
                      .lineLimit(2)
                  } else {
                    Text("Системный промпт шлюза без дополнений")
                      .font(VektorTypography.caption)
                      .foregroundStyle(VektorTheme.textSecondary)
                  }
                }
                Spacer(minLength: 0)
                if settings.activePreset?.id == preset.id {
                  Image(systemName: "checkmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(accent)
                }
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !preset.isBuiltIn {
              Button {
                editingPreset = preset
              } label: {
                Image(systemName: "pencil")
                  .font(.footnote)
                  .foregroundStyle(VektorTheme.textSecondary)
                  .frame(width: VektorTheme.minimumTapTarget, height: VektorTheme.minimumTapTarget)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityLabel("Редактировать пресет")
            }
          }
          .swipeActions(edge: .trailing) {
            if !preset.isBuiltIn {
              Button(role: .destructive) {
                settings.removePreset(preset)
              } label: {
                Label("Удалить", systemImage: "trash")
              }
            }
          }
        }

        Button {
          showsCreateSheet = true
        } label: {
          Label("Создать свой пресет", systemImage: "plus.circle")
            .foregroundStyle(accent)
        }
      } header: {
        VKSectionHeader("Пресеты")
      } footer: {
        Text("Пресет дополняет системный промпт активного шлюза и синхронизируется с Apple Watch.")
      }
      .listRowBackground(VektorTheme.surface)
    }
    .listStyle(.insetGrouped)
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle("Пресеты и персоны")
    .navigationBarTitleDisplayMode(.inline)
    .sheet(isPresented: $showsCreateSheet) {
      NavigationStack {
        PresetEditorSheet(existing: nil)
      }
    }
    .sheet(item: $editingPreset) { preset in
      NavigationStack {
        PresetEditorSheet(existing: preset)
      }
    }
  }
}

private struct PresetEditorSheet: View {
  @EnvironmentObject private var settings: SettingsStore
  @Environment(\.vektorAccent) private var accent
  @Environment(\.dismiss) private var dismiss

  let existing: AssistantPreset?

  @State private var name: String = ""
  @State private var icon: String = "sparkles"
  @State private var systemPrompt: String = ""

  private var canSave: Bool {
    !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    Form {
      Section("Название") {
        TextField("Например: Репетитор по физике", text: $name)
      }

      Section("Иконка") {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 12) {
          ForEach(AssistantPreset.selectableIcons, id: \.self) { symbol in
            let selected = icon == symbol
            Button {
              icon = symbol
            } label: {
              Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(selected ? .white : VektorTheme.textPrimary)
                .frame(width: 40, height: 40)
                .background(selected ? accent : VektorTheme.surfaceSecondary, in: Circle())
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.vertical, 4)
      }

      Section {
        TextEditor(text: $systemPrompt)
          .frame(minHeight: 130)
          .font(VektorTypography.body)
      } header: {
        Text("Инструкция для модели")
      } footer: {
        Text("Опишите стиль ответов, роль, язык или формат (например, формулы в LaTeX, пошаговые объяснения).")
      }

      if let existing, !existing.isBuiltIn {
        Section {
          Button("Удалить пресет", role: .destructive) {
            settings.removePreset(existing)
            dismiss()
          }
        }
      }
    }
    .scrollContentBackground(.hidden)
    .background(VektorTheme.background)
    .navigationTitle(existing == nil ? "Новый пресет" : "Редактировать")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("Отмена") { dismiss() }
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Сохранить") {
          let preset = AssistantPreset(
            id: existing?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: icon,
            systemPrompt: systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
            isBuiltIn: false
          )
          settings.upsertPreset(preset)
          settings.activePresetID = preset.id
          dismiss()
        }
        .disabled(!canSave)
      }
    }
    .onAppear {
      if let existing {
        name = existing.name
        icon = existing.icon
        systemPrompt = existing.systemPrompt
      }
    }
  }
}
