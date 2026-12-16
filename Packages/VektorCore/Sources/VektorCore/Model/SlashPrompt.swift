import Foundation

/// Quick `/` slash-command prompt template triggered in the iPhone composer.
public struct SlashPrompt: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  /// Trigger word without leading slash, e.g. `"переведи"`, `"исправь"`, `"код"`.
  public var command: String
  public var title: String
  /// Prompt prefix inserted into the draft when selected.
  public var template: String
  public var icon: String
  public var isBuiltIn: Bool

  public init(
    id: UUID = UUID(),
    command: String,
    title: String,
    template: String,
    icon: String = "command",
    isBuiltIn: Bool = false
  ) {
    self.id = id
    self.command = command
    self.title = title
    self.template = template
    self.icon = icon
    self.isBuiltIn = isBuiltIn
  }

  public static let builtIn: [SlashPrompt] = [
    SlashPrompt(
      id: UUID(uuidString: "A1000001-0000-4000-8000-000000000001")!,
      command: "переведи",
      title: "Перевести текст",
      template: "Переведи на естественный русский язык, сохранив смысл и стиль:\n\n",
      icon: "character.book.closed",
      isBuiltIn: true
    ),
    SlashPrompt(
      id: UUID(uuidString: "A1000001-0000-4000-8000-000000000002")!,
      command: "исправь",
      title: "Исправить ошибки",
      template: "Исправь грамматику, пунктуацию и сделай текст более ясным, без лишней воды:\n\n",
      icon: "checkmark.seal",
      isBuiltIn: true
    ),
    SlashPrompt(
      id: UUID(uuidString: "A1000001-0000-4000-8000-000000000003")!,
      command: "объясни",
      title: "Объяснить простыми словами",
      template: "Объясни максимально понятно, с простым примером из жизни:\n\n",
      icon: "lightbulb",
      isBuiltIn: true
    ),
    SlashPrompt(
      id: UUID(uuidString: "A1000001-0000-4000-8000-000000000004")!,
      command: "кратко",
      title: "Краткая выжимка",
      template: "Сделай краткую выжимку в виде 3–5 главных тезисов:\n\n",
      icon: "list.bullet.rectangle",
      isBuiltIn: true
    ),
    SlashPrompt(
      id: UUID(uuidString: "A1000001-0000-4000-8000-000000000005")!,
      command: "код",
      title: "Разбор и улучшение кода",
      template: "Проверь этот код на баги, предложи улучшения и объясни изменения:\n\n",
      icon: "chevron.left.forwardslash.chevron.right",
      isBuiltIn: true
    ),
    SlashPrompt(
      id: UUID(uuidString: "A1000001-0000-4000-8000-000000000006")!,
      command: "план",
      title: "Пошаговый план",
      template: "Составь чёткий пошаговый план действий для задачи:\n\n",
      icon: "checklist",
      isBuiltIn: true
    ),
  ]
}
