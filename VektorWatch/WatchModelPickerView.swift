import SwiftUI
import VektorCore

/// Watch-side gateway and model picker. Can be presented as a standalone sheet
/// (`embedded: false`) or pushed inside `WatchSettingsView` (`embedded: true`).
struct WatchModelPickerView: View {
  var embedded: Bool = false

  @EnvironmentObject private var store: WatchStore
  @Environment(\.vektorAccent) private var accent
  @Environment(\.dismiss) private var dismiss

  @State private var manualModel = ""

  var body: some View {
    Group {
      if embedded {
        pickerList
      } else {
        NavigationStack {
          pickerList
        }
      }
    }
  }

  private var pickerList: some View {
    List {
      Section("Шлюз") {
        if store.gateways.isEmpty {
          Text("Откройте Vektor на iPhone для синхронизации шлюзов.")
            .font(.footnote)
            .foregroundStyle(VektorTheme.textSecondary)
        }
        ForEach(store.gateways) { gateway in
          Button {
            store.selectGateway(gateway.id)
            Task { await store.loadModels() }
          } label: {
            HStack(spacing: 4) {
              Text(gateway.name)
                .lineLimit(1)
              Spacer(minLength: 4)
              if store.activeGateway?.id == gateway.id {
                Image(systemName: "checkmark")
                  .foregroundStyle(accent)
              }
            }
          }
        }
      }

      Section("Модель") {
        if let gateway = store.activeGateway {
          Text(gateway.model)
            .font(.footnote)
            .foregroundStyle(VektorTheme.textSecondary)
            .lineLimit(2)
        }

        if store.isLoadingModels {
          HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Загрузка…")
              .font(.footnote)
              .foregroundStyle(VektorTheme.textSecondary)
          }
        }

        ForEach(store.availableModels, id: \.self) { model in
          Button {
            store.selectModel(model)
            if !embedded { dismiss() }
          } label: {
            HStack(spacing: 4) {
              Text(model)
                .lineLimit(1)
              Spacer(minLength: 4)
              if store.activeGateway?.model == model {
                Image(systemName: "checkmark")
                  .foregroundStyle(accent)
              }
            }
          }
        }

        Button("Обновить список") {
          Task { await store.loadModels() }
        }
      }

      Section("Вручную") {
        TextField("ID модели", text: $manualModel)
        if !manualModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Button("Использовать «\(manualModel)»") {
            store.selectModel(manualModel)
            manualModel = ""
            if !embedded { dismiss() }
          }
        }
      }

      if let banner = store.modelPickerBanner {
        Section {
          Text(banner)
            .font(.footnote)
            .foregroundStyle(VektorTheme.danger)
        }
      }
    }
    .navigationTitle("Шлюз и модель")
    .task {
      if store.availableModels.isEmpty {
        await store.loadModels()
      }
    }
    .containerBackground(for: .navigation) { Color.black }
  }
}
