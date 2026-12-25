import Foundation
import Observation

// MARK: - Last picks

@MainActor @Observable final class Preferences {
  struct Stored: Codable {
    var customPlatforms: [CustomPlatform]?
    var lastCustomPlatformID: UUID?
    /// Preset id. Older builds stored the enum raw value, which is the same string.
    var lastPlatform: String?
    var lastLanguage: String?
    var lastRewriteLanguage: String?
    var lastModels: [String: ModelRef] = [:]
    var recentModels: [String: [ModelRef]] = [:]
    var tones: [String: Tone] = [:]
    /// Missing in older builds.
    var defaultAgents: [String: ModelRef]?
  }

  private(set) var stored: Stored {
    didSet { DefaultsKey.store.set(try? JSONEncoder().encode(stored), forKey: DefaultsKey.preferences) }
  }

  init() {
    if let data = DefaultsKey.store.data(forKey: DefaultsKey.preferences), let saved = try? JSONDecoder().decode(Stored.self, from: data) {
      stored = saved
    } else {
      stored = Stored()
    }
  }

  enum Purpose: String { case rewrite, translate, image }

  /// Work that has its own agent in Settings.
  enum AgentTask: String { case flowStep, report }

  func defaultAgent(_ task: AgentTask) -> ModelRef? { stored.defaultAgents?[task.rawValue] }
  func setDefaultAgent(_ agent: ModelRef?, for task: AgentTask) {
    var agents = stored.defaultAgents ?? [:]
    agents[task.rawValue] = agent
    stored.defaultAgents = agents
  }
  /// What runs the task when nothing more specific was picked.
  func agent(for task: AgentTask) -> ModelRef? { defaultAgent(task) ?? lastModel(.rewrite) }

  var customPlatforms: [CustomPlatform] { stored.customPlatforms ?? [] }
  var lastCustomPlatform: CustomPlatform? { customPlatforms.flatMap(\.choices).first { $0.id == stored.lastCustomPlatformID } }
  var lastPresetID: String? { stored.lastPlatform }

  func saveCustomPlatform(_ platform: CustomPlatform) {
    var platforms = customPlatforms
    var clean = platform
    clean.name = clean.name.trimmed
    clean.instruction = clean.instruction.trimmed
    clean.folder = CustomPlatform.normalizedFolder(clean.folder)
    guard !clean.name.isEmpty, (clean.characterLimit ?? 1) > 0,
          clean.variants?.allSatisfy({ !$0.name.trimmed.isEmpty && ($0.characterLimit ?? 1) > 0 }) != false else { return }
    if let index = platforms.firstIndex(where: { $0.id == clean.id }) {
      let updated = clean.choices
      for old in platforms[index].choices {
        let new = updated.first { $0.id == old.id }
        if new == nil || new?.tone != old.tone { stored.tones[old.presetID] = nil }
        if new == nil && stored.lastCustomPlatformID == old.id { stored.lastCustomPlatformID = nil }
      }
      platforms[index] = clean
    } else {
      platforms.append(clean)
    }
    stored.customPlatforms = platforms
  }

  func deleteCustomPlatform(_ id: UUID) {
    guard let platform = customPlatforms.first(where: { $0.id == id }) else { return }
    for choice in platform.choices {
      stored.tones[choice.presetID] = nil
      if stored.lastCustomPlatformID == choice.id { stored.lastCustomPlatformID = nil }
    }
    stored.customPlatforms = customPlatforms.filter { $0.id != id }
  }

  func remember(customPlatform: CustomPlatform) {
    stored.lastPlatform = nil
    stored.lastCustomPlatformID = customPlatform.id
  }

  func tone(for item: RewriteItem) -> Tone {
    stored.tones[item.customPlatformID.map { "custom-" + $0.uuidString } ?? item.platformRaw]
      ?? item.defaultTone
  }

  func setTone(_ tone: Tone, for item: RewriteItem) {
    stored.tones[item.customPlatformID.map { "custom-" + $0.uuidString } ?? item.platformRaw] = tone
  }
  var lastLanguage: Language? { stored.lastLanguage.map(Language.named(code:)) }
  var lastRewriteLanguage: Language? { stored.lastRewriteLanguage.map(Language.named(code:)) }
  func remember(rewriteLanguage: Language?) { stored.lastRewriteLanguage = rewriteLanguage?.code }
  func lastModel(_ purpose: Purpose) -> ModelRef? { stored.lastModels[purpose.rawValue] }
  func recentModels(_ purpose: Purpose) -> [ModelRef] { stored.recentModels[purpose.rawValue] ?? [] }
  func tone(for preset: Preset) -> Tone { stored.tones[preset.id] ?? preset.defaultTone }

  func remember(_ model: ModelRef, for purpose: Purpose) {
    stored.lastModels[purpose.rawValue] = model
    var recent = stored.recentModels[purpose.rawValue] ?? []
    recent.removeAll { $0 == model }
    recent.insert(model, at: 0)
    stored.recentModels[purpose.rawValue] = Array(recent.prefix(4))
  }

  func remember(preset: Preset) {
    stored.lastPlatform = preset.id
    stored.lastCustomPlatformID = nil
  }
  func remember(language: Language) { stored.lastLanguage = language.code }
  func setTone(_ tone: Tone, for preset: Preset) { stored.tones[preset.id] = tone }
}
