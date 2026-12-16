import AVFoundation
import Combine
import Foundation
import SwiftUI
import VektorCore

public enum AppThemeMode: String, CaseIterable, Identifiable, Codable {
  case system
  case light
  case dark

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .system: return "Системная"
    case .light: return "Светлая"
    case .dark: return "Тёмная"
    }
  }

  public var colorScheme: ColorScheme? {
    switch self {
    case .system: return nil
    case .light: return .light
    case .dark: return .dark
    }
  }
}

public enum LayoutDensity: String, CaseIterable, Identifiable, Codable {
  case comfortable
  case compact

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .comfortable: return "Просторная"
    case .compact: return "Компактная"
    }
  }
}

/// Gateways, the active selection, Keychain-backed tokens, and all user preferences.
@MainActor
final class SettingsStore: ObservableObject {
  @Published private(set) var gateways: [GatewayConfig] = []
  @Published var activeGatewayID: UUID?
  @Published var watchAccessEnabled: Bool = false
  @Published var speakAnswersAloud: Bool = false
  /// Context window token budget. `0` means unlimited (no client-side trimming).
  @Published var contextTokenLimit: Int = 64_000
  @Published var lastSyncDescription: String = "Ещё не синхронизировано"

  // Appearance
  @Published var themeMode: AppThemeMode = .system
  @Published var accentPresetRaw: String = "terracotta"
  @Published var answerTextSizeStep: Int = 0
  @Published var useSerifForAnswers: Bool = false
  @Published var layoutDensity: LayoutDensity = .comfortable
  @Published var thinkingStyle: ThinkingAnimationStyle = .claudeSpark
  @Published var chatBackgroundShader: ChatBackgroundShader = .none

  // Chat
  @Published var sendOnReturn: Bool = false
  @Published var autoScrollEnabled: Bool = true
  @Published var hapticsEnabled: Bool = true
  @Published var autoTitleChats: Bool = true
  @Published var showTokenCounter: Bool = true
  @Published var confirmDelete: Bool = true
  @Published var followUpSuggestionsEnabled: Bool = true

  // Slash commands (`/`)
  @Published private(set) var slashPrompts: [SlashPrompt] = SlashPrompt.builtIn

  // Voice
  @Published var dictationLocale: String = "ru-RU"
  @Published var speechVoiceIdentifier: String = ""
  @Published var speechRate: Float = AVSpeechUtteranceDefaultSpeechRate

  // Data
  @Published var autoDeleteDays: Int = 0

  // Watch preferences
  @Published var watchAutoSendAfterDictation: Bool = true
  @Published var watchAODLastAnswerOnly: Bool = true
  @Published var watchConciseAnswers: Bool = true
  @Published private(set) var watchPreferencesUpdatedAt: Date = Date.distantPast

  // Web search & Presets
  @Published var webSearchEnabled: Bool = false
  @Published private(set) var presets: [AssistantPreset] = AssistantPreset.defaultBuiltIns
  @Published var activePresetID: UUID? = AssistantPreset.defaultBuiltIns.first?.id

  private let defaults: UserDefaults
  private var cancellables: Set<AnyCancellable> = []

  private static let tavilyKeychainAccount = "vektor-tavily-api-key"
  private static let presetsKey = "vektor.presets.v1"
  private static let activePresetKey = "vektor.activePresetID"
  private static let webSearchKey = "vektor.webSearchEnabled"
  private static let watchConciseKey = "vektor.watchConciseAnswers"

  private static let gatewaysKey = "vektor.gateways.v1"
  private static let activeKey = "vektor.activeGateway"
  private static let watchAccessKey = "vektor.watchAccessEnabled"
  private static let speakKey = "vektor.speakAnswers"
  private static let contextKey = "vektor.contextTokens"
  private static let themeModeKey = "vektor.themeMode"
  private static let accentPresetKey = "vektor.accentPreset"
  private static let answerTextSizeKey = "vektor.answerTextSizeStep"
  private static let useSerifKey = "vektor.useSerifForAnswers"
  private static let layoutDensityKey = "vektor.layoutDensity"
  private static let sendOnReturnKey = "vektor.sendOnReturn"
  private static let autoScrollKey = "vektor.autoScrollEnabled"
  private static let hapticsKey = "vektor.hapticsEnabled"
  private static let autoTitleKey = "vektor.autoTitleChats"
  private static let showTokenCounterKey = "vektor.showTokenCounter"
  private static let confirmDeleteKey = "vektor.confirmDelete"
  private static let dictationLocaleKey = "vektor.dictationLocale"
  private static let speechVoiceKey = "vektor.speechVoiceIdentifier"
  private static let speechRateKey = "vektor.speechRate"
  private static let autoDeleteDaysKey = "vektor.autoDeleteDays"
  private static let watchAutoSendKey = "vektor.watchAutoSendAfterDictation"
  private static let watchAODKey = "vektor.watchAODLastAnswerOnly"
  private static let watchPrefsUpdatedKey = "vektor.watchPreferencesUpdatedAt"
  private static let followUpsKey = "vektor.followUpSuggestionsEnabled"
  private static let slashPromptsKey = "vektor.slashPrompts.v1"
  private static let thinkingStyleKey = "vektor.thinkingStyle"
  private static let chatShaderKey = "vektor.chatBackgroundShader"

  init(defaults: UserDefaults = SharedContainer.defaults) {
    self.defaults = defaults

    self.watchAccessEnabled = defaults.bool(forKey: Self.watchAccessKey)
    self.speakAnswersAloud = defaults.bool(forKey: Self.speakKey)
    if let storedContext = defaults.object(forKey: Self.contextKey) as? Int {
      self.contextTokenLimit = storedContext == 0 ? 0 : max(1_000, storedContext)
    }

    if let raw = defaults.string(forKey: Self.themeModeKey), let mode = AppThemeMode(rawValue: raw) {
      self.themeMode = mode
    }
    if let raw = defaults.string(forKey: Self.accentPresetKey), !raw.isEmpty {
      self.accentPresetRaw = raw
    }
    self.answerTextSizeStep = min(3, max(-2, defaults.integer(forKey: Self.answerTextSizeKey)))
    self.useSerifForAnswers = defaults.bool(forKey: Self.useSerifKey)
    if let raw = defaults.string(forKey: Self.layoutDensityKey), let density = LayoutDensity(rawValue: raw) {
      self.layoutDensity = density
    }
    if let raw = defaults.string(forKey: Self.thinkingStyleKey) {
      self.thinkingStyle = ThinkingAnimationStyle.from(rawValue: raw)
    }
    if let raw = defaults.string(forKey: Self.chatShaderKey) {
      self.chatBackgroundShader = ChatBackgroundShader.from(rawValue: raw)
    }

    self.sendOnReturn = defaults.bool(forKey: Self.sendOnReturnKey)
    self.autoScrollEnabled = defaults.object(forKey: Self.autoScrollKey) as? Bool ?? true
    self.hapticsEnabled = defaults.object(forKey: Self.hapticsKey) as? Bool ?? true
    self.autoTitleChats = defaults.object(forKey: Self.autoTitleKey) as? Bool ?? true
    self.showTokenCounter = defaults.object(forKey: Self.showTokenCounterKey) as? Bool ?? true
    self.confirmDelete = defaults.object(forKey: Self.confirmDeleteKey) as? Bool ?? true
    self.followUpSuggestionsEnabled = defaults.object(forKey: Self.followUpsKey) as? Bool ?? true
    if let data = defaults.data(forKey: Self.slashPromptsKey),
       let custom = try? JSONDecoder().decode([SlashPrompt].self, from: data) {
      self.slashPrompts = Self.mergeBuiltInSlashPrompts(with: custom)
    }

    self.dictationLocale = defaults.string(forKey: Self.dictationLocaleKey) ?? "ru-RU"
    self.speechVoiceIdentifier = defaults.string(forKey: Self.speechVoiceKey) ?? ""
    if let storedRate = defaults.object(forKey: Self.speechRateKey) as? Float, storedRate > 0 {
      self.speechRate = storedRate
    }

    self.autoDeleteDays = defaults.integer(forKey: Self.autoDeleteDaysKey)
    self.watchAutoSendAfterDictation = defaults.object(forKey: Self.watchAutoSendKey) as? Bool ?? true
    self.watchAODLastAnswerOnly = defaults.object(forKey: Self.watchAODKey) as? Bool ?? true
    self.watchConciseAnswers = defaults.object(forKey: Self.watchConciseKey) as? Bool ?? true
    self.webSearchEnabled = defaults.bool(forKey: Self.webSearchKey)
    if let raw = defaults.string(forKey: Self.activePresetKey), let id = UUID(uuidString: raw) {
      self.activePresetID = id
    }
    if let data = defaults.data(forKey: Self.presetsKey),
       let custom = try? JSONDecoder().decode([AssistantPreset].self, from: data) {
      self.presets = Self.mergeBuiltInPresets(with: custom)
    }
    let ts = defaults.double(forKey: Self.watchPrefsUpdatedKey)
    if ts > 0 {
      self.watchPreferencesUpdatedAt = Date(timeIntervalSince1970: ts)
    }

    load()
    observePreferences()
  }

  private func observePreferences() {
    $watchAccessEnabled.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.watchAccessKey)
    }.store(in: &cancellables)

    $speakAnswersAloud.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.speakKey)
    }.store(in: &cancellables)

    $contextTokenLimit.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.contextKey)
    }.store(in: &cancellables)

    $followUpSuggestionsEnabled.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.followUpsKey)
    }.store(in: &cancellables)

    $themeMode.dropFirst().sink { [weak self] v in
      self?.defaults.set(v.rawValue, forKey: Self.themeModeKey)
    }.store(in: &cancellables)

    $accentPresetRaw.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.accentPresetKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $answerTextSizeStep.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.answerTextSizeKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $useSerifForAnswers.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.useSerifKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $layoutDensity.dropFirst().sink { [weak self] v in
      self?.defaults.set(v.rawValue, forKey: Self.layoutDensityKey)
    }.store(in: &cancellables)

    $sendOnReturn.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.sendOnReturnKey)
    }.store(in: &cancellables)

    $autoScrollEnabled.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.autoScrollKey)
    }.store(in: &cancellables)

    $hapticsEnabled.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.hapticsKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $autoTitleChats.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.autoTitleKey)
    }.store(in: &cancellables)

    $showTokenCounter.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.showTokenCounterKey)
    }.store(in: &cancellables)

    $confirmDelete.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.confirmDeleteKey)
    }.store(in: &cancellables)

    $dictationLocale.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.dictationLocaleKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $speechVoiceIdentifier.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.speechVoiceKey)
    }.store(in: &cancellables)

    $speechRate.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.speechRateKey)
    }.store(in: &cancellables)

    $autoDeleteDays.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.autoDeleteDaysKey)
    }.store(in: &cancellables)

    $watchAutoSendAfterDictation.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.watchAutoSendKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $watchAODLastAnswerOnly.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.watchAODKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $watchConciseAnswers.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.watchConciseKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $webSearchEnabled.dropFirst().sink { [weak self] v in
      self?.defaults.set(v, forKey: Self.webSearchKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $activePresetID.dropFirst().sink { [weak self] v in
      self?.defaults.set(v?.uuidString, forKey: Self.activePresetKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $thinkingStyle.dropFirst().sink { [weak self] v in
      self?.defaults.set(v.rawValue, forKey: Self.thinkingStyleKey)
      self?.touchWatchPreferences()
    }.store(in: &cancellables)

    $chatBackgroundShader.dropFirst().sink { [weak self] v in
      self?.defaults.set(v.rawValue, forKey: Self.chatShaderKey)
    }.store(in: &cancellables)
  }

  private var isApplyingRemoteWatchPreferences = false

  private func touchWatchPreferences() {
    guard !isApplyingRemoteWatchPreferences else { return }
    let now = Date()
    watchPreferencesUpdatedAt = now
    defaults.set(now.timeIntervalSince1970, forKey: Self.watchPrefsUpdatedKey)
  }

  var watchPreferences: WatchPreferences {
    WatchPreferences(
      textSizeStep: answerTextSizeStep,
      hapticsEnabled: hapticsEnabled,
      dictationLocale: dictationLocale,
      autoSendAfterDictation: watchAutoSendAfterDictation,
      aodLastAnswerOnly: watchAODLastAnswerOnly,
      accentPresetRaw: accentPresetRaw,
      useSerifForAnswers: useSerifForAnswers,
      conciseWatchAnswers: watchConciseAnswers,
      webSearchEnabled: webSearchEnabled,
      activePresetID: activePresetID,
      thinkingStyleRaw: thinkingStyle.rawValue,
      updatedAt: watchPreferencesUpdatedAt
    )
  }

  func applyWatchPreferences(_ incoming: WatchPreferences) {
    guard incoming.updatedAt > watchPreferencesUpdatedAt else { return }
    isApplyingRemoteWatchPreferences = true
    defer { isApplyingRemoteWatchPreferences = false }

    answerTextSizeStep = min(3, max(-2, incoming.textSizeStep))
    hapticsEnabled = incoming.hapticsEnabled
    dictationLocale = incoming.dictationLocale
    watchAutoSendAfterDictation = incoming.autoSendAfterDictation
    watchAODLastAnswerOnly = incoming.aodLastAnswerOnly
    accentPresetRaw = incoming.accentPresetRaw
    useSerifForAnswers = incoming.useSerifForAnswers
    watchConciseAnswers = incoming.conciseWatchAnswers
    webSearchEnabled = incoming.webSearchEnabled
    if let presetID = incoming.activePresetID, presets.contains(where: { $0.id == presetID }) {
      activePresetID = presetID
    }
    watchPreferencesUpdatedAt = incoming.updatedAt
    defaults.set(incoming.updatedAt.timeIntervalSince1970, forKey: Self.watchPrefsUpdatedKey)
  }

  // MARK: - Tavily Search Key

  var hasTavilyAPIKey: Bool {
    KeychainStore.hasToken(account: Self.tavilyKeychainAccount)
  }

  func tavilyAPIKey() -> String? {
    KeychainStore.token(account: Self.tavilyKeychainAccount)
  }

  func saveTavilyAPIKey(_ key: String) throws {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      KeychainStore.delete(account: Self.tavilyKeychainAccount)
    } else {
      try KeychainStore.save(token: trimmed, account: Self.tavilyKeychainAccount)
    }
    objectWillChange.send()
  }

  // MARK: - Presets

  var activePreset: AssistantPreset? {
    if let activePresetID, let found = presets.first(where: { $0.id == activePresetID }) {
      return found
    }
    return presets.first
  }

  func effectiveSystemPrompt(for gateway: GatewayConfig) -> String {
    let base = gateway.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let extra = (activePreset?.systemPrompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if extra.isEmpty { return base }
    if base.isEmpty { return extra }
    return base + "\n\n" + extra
  }

  func upsertPreset(_ preset: AssistantPreset) {
    if let idx = presets.firstIndex(where: { $0.id == preset.id }) {
      presets[idx] = preset
    } else {
      presets.append(preset)
    }
    persistPresets()
  }

  func removePreset(_ preset: AssistantPreset) {
    guard !preset.isBuiltIn else { return }
    presets.removeAll { $0.id == preset.id }
    if activePresetID == preset.id {
      activePresetID = presets.first?.id
    }
    persistPresets()
  }

  private func persistPresets() {
    let customOnly = presets.filter { !$0.isBuiltIn }
    if let data = try? JSONEncoder().encode(customOnly) {
      defaults.set(data, forKey: Self.presetsKey)
    }
  }

  private static func mergeBuiltInPresets(with custom: [AssistantPreset]) -> [AssistantPreset] {
    let builtInIDs = Set(AssistantPreset.defaultBuiltIns.map(\.id))
    let filteredCustom = custom.filter { !builtInIDs.contains($0.id) }
    return AssistantPreset.defaultBuiltIns + filteredCustom
  }

  var activeGateway: GatewayConfig? {
    if let activeGatewayID, let match = gateways.first(where: { $0.id == activeGatewayID }) {
      return match
    }
    return gateways.first
  }

  var watchEligibleGateways: [GatewayConfig] {
    gateways.filter(\.syncToWatch)
  }

  func token(for gateway: GatewayConfig) -> String? {
    KeychainStore.token(account: gateway.keychainAccount)
  }

  func hasToken(for gateway: GatewayConfig) -> Bool {
    KeychainStore.hasToken(account: gateway.keychainAccount)
  }

  // MARK: - Mutation

  func upsert(_ gateway: GatewayConfig, token: String?) throws {
    if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      try KeychainStore.save(token: token, account: gateway.keychainAccount)
    }
    if let index = gateways.firstIndex(where: { $0.id == gateway.id }) {
      gateways[index] = gateway
    } else {
      gateways.append(gateway)
    }
    if activeGatewayID == nil {
      activeGatewayID = gateway.id
    }
    persist()
  }

  func duplicate(_ gateway: GatewayConfig) {
    var copy = gateway
    copy.id = UUID()
    copy.name = "\(gateway.name) (копия)"
    copy.keychainAccount = "gateway-\(copy.id.uuidString)"
    if let existingToken = token(for: gateway) {
      try? KeychainStore.save(token: existingToken, account: copy.keychainAccount)
    }
    gateways.append(copy)
    persist()
  }

  func setSyncToWatch(_ enabled: Bool, gatewayID: UUID) {
    guard let index = gateways.firstIndex(where: { $0.id == gatewayID }) else { return }
    guard gateways[index].syncToWatch != enabled else { return }
    gateways[index].syncToWatch = enabled
    persist()
  }

  func remove(_ gateway: GatewayConfig) {
    KeychainStore.delete(account: gateway.keychainAccount)
    gateways.removeAll { $0.id == gateway.id }
    if activeGatewayID == gateway.id {
      activeGatewayID = gateways.first?.id
    }
    persist()
  }

  func setActive(_ id: UUID) {
    guard gateways.contains(where: { $0.id == id }) else { return }
    activeGatewayID = id
    persist()
  }

  /// Adopts a model chosen on the watch. Each gateway keeps a single active model, so the
  /// phone and the watch never disagree about what "this provider" is running.
  func setModel(_ model: String, gatewayID: UUID) {
    let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let index = gateways.firstIndex(where: { $0.id == gatewayID }) else { return }
    guard gateways[index].model != trimmed else { return }
    gateways[index].model = trimmed
    persist()
  }

  func makeDefaultGatewayIfNeeded() {
    guard gateways.isEmpty else { return }
    let gateway = GatewayConfig.makeDefault()
    gateways = [gateway]
    activeGatewayID = gateway.id
    persist()
  }

  // MARK: - Persistence

  private func load() {
    if let data = defaults.data(forKey: Self.gatewaysKey),
       let decoded = try? JSONDecoder().decode([GatewayConfig].self, from: data) {
      gateways = decoded
    }
    if let raw = defaults.string(forKey: Self.activeKey),
       let id = UUID(uuidString: raw),
       gateways.contains(where: { $0.id == id }) {
      activeGatewayID = id
    } else {
      activeGatewayID = gateways.first?.id
    }
    makeDefaultGatewayIfNeeded()
  }

  private func persist() {
    if let data = try? JSONEncoder().encode(gateways) {
      defaults.set(data, forKey: Self.gatewaysKey)
    }
    defaults.set(activeGatewayID?.uuidString, forKey: Self.activeKey)
    SharedContainer.activeGatewayIdentifier = activeGatewayID
  }

  /// Snapshot for the watch: gateways allowed for watch sync plus the active selection.
  func gatewaySnapshot() -> ([GatewayConfig], UUID?) {
    let allowed = watchEligibleGateways
    let active = allowed.first(where: { $0.id == activeGatewayID })?.id ?? allowed.first?.id
    return (allowed, active)
  }

  /// Maps `answerTextSizeStep` (-2...3) to a DynamicTypeSize for assistant answers.
  var answerDynamicTypeSize: DynamicTypeSize {
    switch answerTextSizeStep {
    case ...(-2): return .xSmall
    case -1: return .small
    case 0: return .large
    case 1: return .xLarge
    case 2: return .xxLarge
    default: return .xxxLarge
    }
  }

  // MARK: - Slash Prompts

  func upsertSlashPrompt(_ prompt: SlashPrompt) {
    var item = prompt
    item.command = item.command
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "/", with: "")
      .lowercased()
    item.isBuiltIn = false
    if let idx = slashPrompts.firstIndex(where: { $0.id == item.id }) {
      slashPrompts[idx] = item
    } else {
      slashPrompts.append(item)
    }
    persistSlashPrompts()
  }

  func removeSlashPrompt(_ prompt: SlashPrompt) {
    guard !prompt.isBuiltIn else { return }
    slashPrompts.removeAll { $0.id == prompt.id }
    persistSlashPrompts()
  }

  private func persistSlashPrompts() {
    let custom = slashPrompts.filter { !$0.isBuiltIn }
    if let data = try? JSONEncoder().encode(custom) {
      defaults.set(data, forKey: Self.slashPromptsKey)
    }
  }

  private static func mergeBuiltInSlashPrompts(with custom: [SlashPrompt]) -> [SlashPrompt] {
    let builtInIDs = Set(SlashPrompt.builtIn.map(\.id))
    let filteredCustom = custom.filter { !builtInIDs.contains($0.id) }
    return SlashPrompt.builtIn + filteredCustom
  }

  /// Human-readable label for `contextTokenLimit`.
  var contextLimitDisplay: String {
    switch contextTokenLimit {
    case 0: return "Без лимита"
    case 1_000_000...: return "\(contextTokenLimit / 1_000_000)M токенов"
    default: return "\(contextTokenLimit / 1_000)k токенов"
    }
  }
}
