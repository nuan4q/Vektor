import Foundation
import SwiftUI

/// 10 smooth 60fps AI thinking indicator styles inspired by top AI apps.
public enum ThinkingAnimationStyle: String, CaseIterable, Identifiable, Codable, Sendable {
  case claudeSpark
  case geminiOrb
  case smoothWave
  case searchOrbit
  case pulseCircle
  case equalizerBars
  case helixDots
  case neuralGrid
  case shimmerText
  case pendulum

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .claudeSpark: return "Искра (Claude)"
    case .geminiOrb: return "Орб (Gemini)"
    case .smoothWave: return "Плавная волна"
    case .searchOrbit: return "Орбита (Perplexity)"
    case .pulseCircle: return "Пульс (ChatGPT)"
    case .equalizerBars: return "Эквалайзер"
    case .helixDots: return "Спираль ДНК"
    case .neuralGrid: return "Нейросеть 3×3"
    case .shimmerText: return "Блик текста"
    case .pendulum: return "Маятник"
    }
  }

  public static func from(rawValue: String) -> ThinkingAnimationStyle {
    ThinkingAnimationStyle(rawValue: rawValue) ?? .claudeSpark
  }
}

/// 10 unique GPU-accelerated Metal background shaders for the iPhone chat screen (plus `.none`).
public enum ChatBackgroundShader: String, CaseIterable, Identifiable, Codable, Sendable {
  case none
  case geminiAurora
  case northernLights
  case warmSilk
  case liquidPlasma
  case cosmicNebula
  case oceanCaustics
  case neonMist
  case lavaLamp
  case prismLight
  case starlightDrift

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .none: return "Без шейдера"
    case .geminiAurora: return "Gemini Сияние"
    case .northernLights: return "Северное сияние"
    case .warmSilk: return "Тёплый шёлк"
    case .liquidPlasma: return "Жидкая плазма"
    case .cosmicNebula: return "Туманность"
    case .oceanCaustics: return "Каустики океана"
    case .neonMist: return "Неоновый туман"
    case .lavaLamp: return "Лава-лампа"
    case .prismLight: return "Призма света"
    case .starlightDrift: return "Звёздный дрейф"
    }
  }

  /// Metal function name in `VektorShaders.metal`.
  public var metalFunctionName: String? {
    switch self {
    case .none: return nil
    case .geminiAurora: return "vektorGeminiAurora"
    case .northernLights: return "vektorNorthernLights"
    case .warmSilk: return "vektorWarmSilk"
    case .liquidPlasma: return "vektorLiquidPlasma"
    case .cosmicNebula: return "vektorCosmicNebula"
    case .oceanCaustics: return "vektorOceanCaustics"
    case .neonMist: return "vektorNeonMist"
    case .lavaLamp: return "vektorLavaLamp"
    case .prismLight: return "vektorPrismLight"
    case .starlightDrift: return "vektorStarlightDrift"
    }
  }

  public static func from(rawValue: String) -> ChatBackgroundShader {
    ChatBackgroundShader(rawValue: rawValue) ?? .none
  }
}

// MARK: - Environment Key for Thinking Style (Swift 5.9 compatible, no @Entry)

private struct VektorThinkingStyleKey: EnvironmentKey {
  static let defaultValue: ThinkingAnimationStyle = .claudeSpark
}

public extension EnvironmentValues {
  var vektorThinkingStyle: ThinkingAnimationStyle {
    get { self[VektorThinkingStyleKey.self] }
    set { self[VektorThinkingStyleKey.self] = newValue }
  }
}
