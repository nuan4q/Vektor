import AppIntents
import Foundation
import VektorCore

/// Siri / Action Button / Shortcuts integration: "Спросить Vektor".
/// Runs directly against the active gateway and returns the spoken/displayed answer.
struct AskVektorIntent: AppIntent {
  static var title: LocalizedStringResource = "Спросить Vektor"
  static var description = IntentDescription("Задать вопрос активной модели в Vektor и получить ответ.")
  static var openAppWhenRun: Bool = false

  @Parameter(title: "Вопрос", requestValueDialog: IntentDialog("Что спросить у Vektor?"))
  var question: String

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .result(dialog: "Вопрос пустой.")
    }

    let defaults = SharedContainer.defaults
    guard let data = defaults.data(forKey: "vektor.gateways.v1"),
          let gateways = try? JSONDecoder().decode([GatewayConfig].self, from: data),
          !gateways.isEmpty else {
      return .result(dialog: "Сначала настройте шлюз в Vektor.")
    }

    let activeID = SharedContainer.activeGatewayIdentifier
    let gateway = gateways.first(where: { $0.id == activeID }) ?? gateways[0]
    guard let token = KeychainStore.token(account: gateway.keychainAccount), !token.isEmpty else {
      return .result(dialog: "Не сохранён API-токен для шлюза \(gateway.name).")
    }

    let pinning: PinningConfiguration?
    if gateway.requiresCertificatePinning {
      let config = PinningConfiguration.fromUserInput(gateway.pinnedCertificateHashes.joined(separator: "\n"))
      pinning = config.isEnabled ? config : nil
    } else {
      pinning = nil
    }

    let client = ChatCompletionClient(pinning: pinning, timeouts: .init(firstByte: 30, resource: 60))
    defer { client.invalidate() }

    do {
      let reply = try await client.sendOnce(
        gateway: gateway,
        token: token,
        messages: [ChatMessage(role: .user, text: trimmed)]
      )
      let plain = SpeechTextFormatter.plainText(from: reply)
      return .result(dialog: IntentDialog(stringLiteral: plain.isEmpty ? reply : plain))
    } catch {
      let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      return .result(dialog: IntentDialog(stringLiteral: "Ошибка: \(msg)"))
    }
  }
}

/// Shared handoff bridge for `vektor://share?text=...` and `ShareToVektorIntent`.
@MainActor
final class VektorShareBridge: ObservableObject {
  static let shared = VektorShareBridge()
  @Published var pendingDraft: String?

  func enqueue(text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    pendingDraft = trimmed
  }

  func consume() -> String? {
    let value = pendingDraft
    pendingDraft = nil
    return value
  }
}

/// Opens Vektor with shared text pre-filled in a new chat (works in iOS Share Sheet via Shortcuts with 0 extra App IDs).
struct ShareToVektorIntent: AppIntent {
  static var title: LocalizedStringResource = "Отправить в Vektor"
  static var description = IntentDescription("Открыть Vektor с переданным текстом или ссылкой в новом чате.")
  static var openAppWhenRun: Bool = true

  @Parameter(title: "Текст или ссылка")
  var text: String

  @MainActor
  func perform() async throws -> some IntentResult {
    VektorShareBridge.shared.enqueue(text: text)
    return .result()
  }
}

struct VektorAppShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: AskVektorIntent(),
      phrases: [
        "Спроси \(.applicationName)",
        "Спросить \(.applicationName)",
        "Вопрос \(.applicationName)",
      ],
      shortTitle: "Спросить Vektor",
      systemImageName: "sparkles"
    )
    AppShortcut(
      intent: ShareToVektorIntent(),
      phrases: [
        "Отправить в \(.applicationName)",
        "Поделиться в \(.applicationName)",
      ],
      shortTitle: "Отправить в Vektor",
      systemImageName: "square.and.arrow.up"
    )
  }
}
