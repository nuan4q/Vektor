import Foundation

/// A reusable persona / system-prompt preset (built-in or user-created).
public struct AssistantPreset: Codable, Sendable, Identifiable, Hashable {
  public var id: UUID
  public var name: String
  public var icon: String
  public var systemPrompt: String
  public var isBuiltIn: Bool

  public init(
    id: UUID = UUID(),
    name: String,
    icon: String = "sparkles",
    systemPrompt: String,
    isBuiltIn: Bool = false
  ) {
    self.id = id
    self.name = name
    self.icon = icon
    self.systemPrompt = systemPrompt
    self.isBuiltIn = isBuiltIn
  }

  /// Stable IDs for built-in presets so phone and watch agree on selection.
  public static let defaultBuiltIns: [AssistantPreset] = [
    AssistantPreset(
      id: UUID(uuidString: "11111111-1111-1111-1111-111111111101")!,
      name: "Обычный",
      icon: "sparkles",
      systemPrompt: "",
      isBuiltIn: true
    ),
    AssistantPreset(
      id: UUID(uuidString: "11111111-1111-1111-1111-111111111102")!,
      name: "Учёба и математика",
      icon: "function",
      systemPrompt: "Объясняй пошагово, чётко и понятно. Все формулы оформляй в LaTeX ($...$ или $$...$$). В конце выделяй итоговый ответ.",
      isBuiltIn: true
    ),
    AssistantPreset(
      id: UUID(uuidString: "11111111-1111-1111-1111-111111111103")!,
      name: "Программист",
      icon: "chevron.left.forwardslash.chevron.right",
      systemPrompt: "Ты опытный инженер. Отвечай точно, без воды, приводи рабочий чистый код с указанием языка в блоках кода и коротко объясняй ключевые решения.",
      isBuiltIn: true
    ),
    AssistantPreset(
      id: UUID(uuidString: "11111111-1111-1111-1111-111111111104")!,
      name: "Переводчик",
      icon: "globe",
      systemPrompt: "Переводи естественно и точно, сохраняя стиль оригинала. Если текст на русском — переведи на английский, если на другом языке — переведи на русский.",
      isBuiltIn: true
    ),
    AssistantPreset(
      id: UUID(uuidString: "11111111-1111-1111-1111-111111111105")!,
      name: "Кратко",
      icon: "bolt.fill",
      systemPrompt: "Отвечай максимально кратко и по делу: 2–4 предложения или короткий список, без вводных фраз.",
      isBuiltIn: true
    ),
  ]

  /// Curated SF Symbols offered when the user creates a custom preset.
  public static let selectableIcons: [String] = [
    "sparkles", "function", "chevron.left.forwardslash.chevron.right", "globe",
    "bolt.fill", "book.fill", "pencil", "lightbulb.fill",
    "brain", "graduationcap.fill", "briefcase.fill", "heart.fill",
  ]
}
