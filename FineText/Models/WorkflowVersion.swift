import Foundation
import SwiftData

/// Supported publishing destinations across the workspace.
enum PublishingPlatform: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
  case x
  case threads
  case instagram
  case facebook
  case linkedin
  case youtube
  case tiktok

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .x: "X"
    case .threads: "Threads"
    case .instagram: "Instagram"
    case .facebook: "Facebook"
    case .linkedin: "LinkedIn"
    case .youtube: "YouTube"
    case .tiktok: "TikTok"
    }
  }

  var symbolName: String {
    switch self {
    case .x: "bubble.left.and.text.bubble.right"
    case .threads: "at"
    case .instagram: "camera.aperture"
    case .facebook: "person.2.square.stack"
    case .linkedin: "briefcase"
    case .youtube: "play.rectangle.fill"
    case .tiktok: "music.note.tv"
    }
  }

  var defaultPresetID: String {
    switch self {
    case .x: "x"
    case .threads: "threads"
    case .instagram: "instagram"
    case .facebook: "facebook"
    case .linkedin: "linkedin"
    case .youtube: "youtube"
    case .tiktok: "tiktok"
    }
  }

  var characterLimit: Int? {
    switch self {
    case .x: 280
    case .threads: 500
    case .instagram: 2200
    case .facebook: 63206
    case .linkedin: 3000
    case .youtube: 5000
    case .tiktok: 2200
    }
  }

  var requiresVideo: Bool {
    self == .youtube
  }

  var requiresMedia: Bool {
    switch self {
    case .instagram, .youtube, .tiktok: true
    case .x, .threads, .facebook, .linkedin: false
    }
  }

  var supportsCarousel: Bool {
    switch self {
    case .threads, .instagram, .linkedin, .facebook, .x: true
    case .youtube, .tiktok: false
    }
  }

  var defaultAspectRatio: String {
    switch self {
    case .youtube: "16:9"
    case .tiktok: "9:16"
    case .instagram: "4:5"
    case .x, .threads, .facebook, .linkedin: "16:9"
    }
  }

  var isMeteredAPI: Bool {
    self == .x
  }
}

enum StepCategory: String, CaseIterable, Codable, Identifiable, Sendable {
  case text
  case filmStudio
  case workflow

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .text: "TEXT"
    case .filmStudio: "FILM STUDIO"
    case .workflow: "WORKFLOW"
    }
  }
}

enum StepDataType: String, CaseIterable, Codable, Hashable, Sendable {
  case text
  case references
  case image
  case video
  case audio
  case narration
  case music
  case composition
}

enum MediaGenerationLocation: String, CaseIterable, Codable, Hashable, Sendable {
  case cloud
  case local

  var displayName: String {
    switch self {
    case .cloud: "Cloud"
    case .local: "Local on Mac"
    }
  }
}

enum StepKind: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
  case originalText
  case findReferences
  case factCheck
  case translate
  case rewrite
  case humanize
  case generateImage
  case generateVideo
  case generateAudio
  case generateNarrative
  case generateNarration
  case generateMusic
  case splitByPlatform
  case compose
  case review

  var id: String { rawValue }

  var title: String {
    switch self {
    case .originalText: "Original Text"
    case .findReferences: "Find References"
    case .factCheck: "Fact Check"
    case .translate: "Translate"
    case .rewrite: "Rewrite"
    case .humanize: "Humanize"
    case .generateImage: "Generate Image"
    case .generateVideo: "Generate Video"
    case .generateAudio: "Generate Audio"
    case .generateNarrative: "Generate Narrative"
    case .generateNarration: "Generate Narration"
    case .generateMusic: "Generate Music"
    case .splitByPlatform: "Split by Platform"
    case .compose: "Compose"
    case .review: "Review"
    }
  }

  var subtitle: String {
    switch self {
    case .originalText: "Supplies the starting content."
    case .findReferences: "Searches for relevant sources and supporting material."
    case .factCheck: "Checks claims against retrieved sources and flags uncertainty."
    case .translate: "Translates into one or more selected languages."
    case .rewrite: "Changes structure, tone, length, or style."
    case .humanize: "Improves natural wording using FineText's humanization process."
    case .generateImage: "Creates images through Film Studio or image models."
    case .generateVideo: "Creates video clips through Film Studio."
    case .generateAudio: "Produces supported audio assets or accepts imported audio."
    case .generateNarrative: "Writes a story, script, or voiceover text."
    case .generateNarration: "Converts a script into spoken audio through Film Studio."
    case .generateMusic: "Creates background music through Film Studio."
    case .splitByPlatform: "Creates independent versions for selected destinations."
    case .compose: "Combines text and selected media into a platform-specific post."
    case .review: "Presents the finished content for approval."
    }
  }

  var symbolName: String {
    switch self {
    case .originalText: "doc.text"
    case .findReferences: "magnifyingglass.circle"
    case .factCheck: "checkmark.shield"
    case .translate: "globe"
    case .rewrite: "pencil.and.outline"
    case .humanize: "wand.and.sparkles"
    case .generateImage: "photo.badge.plus"
    case .generateVideo: "film"
    case .generateAudio: "waveform"
    case .generateNarrative: "text.book.closed"
    case .generateNarration: "mic.fill"
    case .generateMusic: "music.note"
    case .splitByPlatform: "arrow.triangle.branch"
    case .compose: "square.stack.3d.up"
    case .review: "checkmark.circle"
    }
  }

  var category: StepCategory {
    switch self {
    case .findReferences, .factCheck, .translate, .rewrite, .humanize:
      return .text
    case .generateImage, .generateVideo, .generateAudio, .generateNarrative, .generateNarration, .generateMusic:
      return .filmStudio
    case .originalText, .splitByPlatform, .compose, .review:
      return .workflow
    }
  }

  var requiresFilmStudio: Bool {
    switch self {
    case .generateVideo, .generateNarration, .generateMusic, .generateAudio:
      return true
    default:
      return false
    }
  }

  var isPaidOrExternal: Bool {
    switch self {
    case .originalText, .splitByPlatform, .compose, .review:
      return false
    default:
      return true
    }
  }

  var outputType: StepDataType {
    switch self {
    case .originalText, .translate, .rewrite, .humanize, .generateNarrative, .review:
      return .text
    case .findReferences, .factCheck:
      return .references
    case .generateImage:
      return .image
    case .generateVideo:
      return .video
    case .generateAudio:
      return .audio
    case .generateNarration:
      return .narration
    case .generateMusic:
      return .music
    case .splitByPlatform, .compose:
      return .composition
    }
  }

  static var addableKinds: [StepKind] {
    allCases.filter { $0 != .originalText }
  }
}

struct WorkflowStepDefinition: Codable, Identifiable, Hashable, Sendable {
  var id: UUID
  var kind: StepKind
  var title: String
  /// Nil means this step is SHARED (above the split); non-nil means it belongs to a specific platform branch.
  var branchPlatform: PublishingPlatform?
  var orderIndex: Int
  var instructions: String
  var targetLanguageCode: String?
  var toneRaw: String?
  var presetID: String?
  var modelRef: ModelRef?
  var preferredAccountID: UUID?
  var durationSeconds: Int?
  var aspectRatio: String?
  var generationLocation: MediaGenerationLocation
  var requiresReview: Bool
  var splitPlatforms: [PublishingPlatform]

  init(
    id: UUID = UUID(),
    kind: StepKind,
    title: String? = nil,
    branchPlatform: PublishingPlatform? = nil,
    orderIndex: Int = 0,
    instructions: String = "",
    targetLanguageCode: String? = nil,
    toneRaw: String? = nil,
    presetID: String? = nil,
    modelRef: ModelRef? = nil,
    preferredAccountID: UUID? = nil,
    durationSeconds: Int? = nil,
    aspectRatio: String? = nil,
    generationLocation: MediaGenerationLocation = .cloud,
    requiresReview: Bool = false,
    splitPlatforms: [PublishingPlatform] = []
  ) {
    self.id = id
    self.kind = kind
    self.title = title ?? kind.title
    self.branchPlatform = branchPlatform
    self.orderIndex = orderIndex
    self.instructions = instructions
    self.targetLanguageCode = targetLanguageCode
    self.toneRaw = toneRaw
    self.presetID = presetID
    self.modelRef = modelRef
    self.preferredAccountID = preferredAccountID
    self.durationSeconds = durationSeconds
    self.aspectRatio = aspectRatio
    self.generationLocation = generationLocation
    self.requiresReview = requiresReview
    self.splitPlatforms = splitPlatforms
  }

  var isShared: Bool {
    branchPlatform == nil && kind != .splitByPlatform
  }

  var displayLabel: String {
    if kind == .translate, let code = targetLanguageCode {
      let langName = Language.named(code: code).name
      return "Translate → \(langName)"
    }
    return title.isEmpty ? kind.title : title
  }

  /// Hash of configuration settings used to detect stale downstream results when a step changes.
  var configurationFingerprint: String {
    [
      kind.rawValue,
      branchPlatform?.rawValue ?? "shared",
      instructions,
      targetLanguageCode ?? "",
      toneRaw ?? "",
      presetID ?? "",
      modelRef?.modelID ?? "",
      durationSeconds.map(String.init) ?? "",
      aspectRatio ?? "",
      generationLocation.rawValue,
    ].joined(separator: "|")
  }
}

struct WorkflowEdge: Codable, Identifiable, Hashable, Sendable {
  var id: UUID
  var fromStepID: UUID
  var toStepID: UUID
  var dataType: StepDataType

  init(id: UUID = UUID(), fromStepID: UUID, toStepID: UUID, dataType: StepDataType = .text) {
    self.id = id
    self.fromStepID = fromStepID
    self.toStepID = toStepID
    self.dataType = dataType
  }
}

/// Immutable version snapshot of a saved flow.
@Model final class WorkflowVersion {
  var id = UUID()
  var workflowID = UUID()
  var versionNumber = 1
  var changeNote = ""
  var createdAt = Date.now
  var stepsData = Data()
  var edgesData = Data()
  var workflow: Workflow?

  init(workflowID: UUID, versionNumber: Int, changeNote: String = "", steps: [WorkflowStepDefinition], edges: [WorkflowEdge] = []) {
    self.workflowID = workflowID
    self.versionNumber = versionNumber
    self.changeNote = changeNote
    self.stepsData = (try? JSONEncoder().encode(steps)) ?? Data()
    let resolvedEdges = edges.isEmpty ? WorkflowGraphBuilder.deriveEdges(from: steps) : edges
    self.edgesData = (try? JSONEncoder().encode(resolvedEdges)) ?? Data()
  }

  var steps: [WorkflowStepDefinition] {
    get { (try? JSONDecoder().decode([WorkflowStepDefinition].self, from: stepsData)) ?? [] }
    set {
      stepsData = (try? JSONEncoder().encode(newValue)) ?? Data()
      edgesData = (try? JSONEncoder().encode(WorkflowGraphBuilder.deriveEdges(from: newValue))) ?? Data()
    }
  }

  var edges: [WorkflowEdge] {
    get { (try? JSONDecoder().decode([WorkflowEdge].self, from: edgesData)) ?? [] }
    set { edgesData = (try? JSONEncoder().encode(newValue)) ?? Data() }
  }

  var targetPlatforms: [PublishingPlatform] {
    if let split = steps.first(where: { $0.kind == .splitByPlatform }), !split.splitPlatforms.isEmpty {
      return split.splitPlatforms
    }
    var platforms: [PublishingPlatform] = []
    for step in steps {
      if let p = step.branchPlatform, !platforms.contains(p) { platforms.append(p) }
    }
    return platforms
  }

  var sharedSteps: [WorkflowStepDefinition] {
    steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
  }

  func branchSteps(for platform: PublishingPlatform) -> [WorkflowStepDefinition] {
    steps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
  }

  /// Compact ordered summary displayed under the saved-flow picker in New Text.
  var orderedStepSummary: String {
    var parts: [String] = []
    for step in sharedSteps where step.kind != .originalText {
      if step.kind == .splitByPlatform {
        let count = targetPlatforms.count
        parts.append("Split: \(count) platform\(count == 1 ? "" : "s")")
      } else if step.kind == .translate, let code = step.targetLanguageCode {
        parts.append("Translate \(code.uppercased())")
      } else {
        parts.append(step.title)
      }
    }
    if parts.isEmpty {
      return targetPlatforms.isEmpty ? "Original Text" : "Split: \(targetPlatforms.count) platforms"
    }
    return parts.joined(separator: " → ")
  }
}

/// Derives explicit typed DAG edges from an ordered shared+branched step list.
enum WorkflowGraphBuilder {
  static func deriveEdges(from steps: [WorkflowStepDefinition]) -> [WorkflowEdge] {
    let shared = steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    var edges: [WorkflowEdge] = []
    for idx in 1..<shared.count {
      let prev = shared[idx - 1]
      let curr = shared[idx]
      edges.append(WorkflowEdge(fromStepID: prev.id, toStepID: curr.id, dataType: prev.kind.outputType))
    }

    let splitAnchor = shared.first(where: { $0.kind == .splitByPlatform }) ?? shared.last
    let branchPlatforms = Set(steps.compactMap(\.branchPlatform))
    for platform in PublishingPlatform.allCases where branchPlatforms.contains(platform) {
      let branch = steps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
      guard let first = branch.first else { continue }
      if let anchor = splitAnchor {
        edges.append(WorkflowEdge(fromStepID: anchor.id, toStepID: first.id, dataType: anchor.kind.outputType))
      }
      for idx in 1..<branch.count {
        let prev = branch[idx - 1]
        let curr = branch[idx]
        edges.append(WorkflowEdge(fromStepID: prev.id, toStepID: curr.id, dataType: prev.kind.outputType))
      }
    }
    return edges
  }
}
