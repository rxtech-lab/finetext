import Foundation
import SwiftData

/// Supported publishing destinations and connected email providers across the workspace.
enum PublishingPlatform: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
  case x
  case threads
  case instagram
  case facebook
  case linkedin
  case youtube
  case tiktok
  case gmail
  case outlook

  var id: String { rawValue }

  var isEmail: Bool {
    self == .gmail || self == .outlook
  }

  static var socialPlatforms: [PublishingPlatform] {
    allCases.filter { !$0.isEmail }
  }

  static var emailPlatforms: [PublishingPlatform] {
    [.gmail, .outlook]
  }

  var displayName: String {
    switch self {
    case .x: "X"
    case .threads: "Threads"
    case .instagram: "Instagram"
    case .facebook: "Facebook"
    case .linkedin: "LinkedIn"
    case .youtube: "YouTube"
    case .tiktok: "TikTok"
    case .gmail: "Gmail"
    case .outlook: "Outlook"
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
    case .gmail: "envelope.fill"
    case .outlook: "envelope.open.fill"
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
    case .gmail, .outlook: "email"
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
    case .gmail, .outlook: nil
    }
  }

  var requiresVideo: Bool {
    self == .youtube
  }

  var requiresMedia: Bool {
    switch self {
    case .instagram, .youtube, .tiktok: true
    case .x, .threads, .facebook, .linkedin, .gmail, .outlook: false
    }
  }

  var supportsCarousel: Bool {
    switch self {
    case .threads, .instagram, .linkedin, .facebook, .x: true
    case .youtube, .tiktok, .gmail, .outlook: false
    }
  }

  var defaultAspectRatio: String {
    switch self {
    case .youtube: "16:9"
    case .tiktok: "9:16"
    case .instagram: "4:5"
    case .x, .threads, .facebook, .linkedin, .gmail, .outlook: "16:9"
    }
  }

  var isMeteredAPI: Bool {
    self == .x
  }

  var supportsBrowserShare: Bool {
    switch self {
    case .x, .threads, .instagram, .facebook, .linkedin: true
    case .youtube, .tiktok, .gmail, .outlook: false
    }
  }

  /// Whether this publishing destination natively renders Markdown syntax or requires plain text.
  var textFormat: PlatformTextFormat {
    switch self {
    case .x, .threads, .instagram, .facebook, .linkedin, .youtube, .tiktok, .gmail, .outlook:
      .plainText
    }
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

struct FilmVideoModel: Codable, Identifiable, Sendable {
  let id: String
  let displayName: String
  let provider: String?
  let creditsPerUnit: Double?
  let unit: String?
  let isDefault: Bool?

  // Film Studio's text-to-video durations at 720p.
  static func durations(for id: String) -> [Int] {
    let name = id.lowercased()
    if name.contains("/"), !name.hasPrefix("google/veo-") { return Array(3...15) }
    if name == "gemini-omni-1.2-flash" { return Array(3...15) }
    if name == "gemini-omni-1.1-flash" { return Array(3...10) }
    return name.contains("veo-2") ? [5, 6, 8] : [4, 6, 8]
  }
}

enum FilmStudioMode: String, CaseIterable, Codable, Sendable {
  case remotion, threeD, combined

  var title: String {
    switch self {
    case .remotion: "Remotion"
    case .threeD: "3D"
    case .combined: "Remotion + 3D"
    }
  }
}

enum StepKind: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
  case originalText
  case findReferences
  case factCheck
  case grammarFix
  case webCheck
  case sourcePageCheck
  case newsCheck
  case referenceCheck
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
  case sendEmail

  var id: String { rawValue }

  var title: String {
    switch self {
    case .originalText: "Original Text"
    case .findReferences: "Find References"
    case .factCheck: "Fact Check"
    case .grammarFix: "Grammar Fix"
    case .webCheck: "Web Check"
    case .sourcePageCheck: "Source Page Check"
    case .newsCheck: "News Check"
    case .referenceCheck: "Reference Check"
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
    case .sendEmail: "Send Email"
    }
  }

  var subtitle: String {
    switch self {
    case .originalText: "Supplies the starting content."
    case .findReferences: "Searches for relevant sources and supporting material."
    case .factCheck: "Checks claims against retrieved sources and flags uncertainty."
    case .grammarFix: "Correct grammar, spelling and punctuation without rewriting."
    case .webCheck: "Compare factual claims with web search results."
    case .sourcePageCheck: "Read linked pages and compare them with the draft."
    case .newsCheck: "Check dates and events against recent reporting."
    case .referenceCheck: "Verify citations, quotations and attributions in the text."
    case .translate: "Translates into one or more selected languages."
    case .rewrite: "Changes structure, tone, length, or style."
    case .humanize: "Improves natural wording using FineText's humanization process."
    case .generateImage: "Creates images through Film Studio or image models."
    case .generateVideo: "Generate with a video model or render an editable Film Studio composition."
    case .generateAudio: "Produces supported audio assets or accepts imported audio."
    case .generateNarrative: "Writes a story, script, or voiceover text."
    case .generateNarration: "Converts a script into spoken audio through Film Studio."
    case .generateMusic: "Creates background music through Film Studio."
    case .splitByPlatform: "Creates independent versions for selected destinations."
    case .compose: "Combines text and selected media into a platform-specific post."
    case .review: "Presents the finished content for approval."
    case .sendEmail: "Sends the step's text via a connected Gmail or Outlook account."
    }
  }

  var symbolName: String {
    switch self {
    case .originalText: "doc.text"
    case .findReferences: "magnifyingglass.circle"
    case .factCheck: "checkmark.shield"
    case .grammarFix: "text.badge.checkmark"
    case .webCheck: "globe.americas"
    case .sourcePageCheck: "doc.text.magnifyingglass"
    case .newsCheck: "newspaper"
    case .referenceCheck: "quote.bubble"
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
    case .sendEmail: "envelope.fill"
    }
  }

  var category: StepCategory {
    switch self {
    case .findReferences, .factCheck, .grammarFix, .webCheck, .sourcePageCheck, .newsCheck, .referenceCheck, .translate, .rewrite, .humanize:
      return .text
    case .generateImage, .generateVideo, .generateAudio, .generateNarrative, .generateNarration, .generateMusic:
      return .filmStudio
    case .originalText, .splitByPlatform, .compose, .review, .sendEmail:
      return .workflow
    }
  }

  var modelKind: ModelKind? {
    switch self {
    case .findReferences, .factCheck, .grammarFix, .webCheck, .sourcePageCheck, .newsCheck, .referenceCheck, .translate, .rewrite, .humanize, .generateNarrative: .text
    case .generateImage: .image
    case .originalText, .splitByPlatform, .compose, .review, .sendEmail,
         .generateVideo, .generateAudio, .generateNarration, .generateMusic: nil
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
    case .originalText, .grammarFix, .translate, .rewrite, .humanize, .generateNarrative, .review, .sendEmail:
      return .text
    case .findReferences, .factCheck, .webCheck, .sourcePageCheck, .newsCheck, .referenceCheck:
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

  var isWritingCheck: Bool { self == .grammarFix || outputType == .references }

  var usesSearch: Bool {
    [.webCheck, .newsCheck, .referenceCheck, .findReferences].contains(self)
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
  var outputFormatRaw: String?
  var modelRef: ModelRef?
  var preferredAccountID: UUID?
  var durationSeconds: Int?
  var aspectRatio: String?
  // Older flow versions predate composition modes.
  var filmStudioMode: FilmStudioMode?
  /// Nil keeps existing editable compositions local, even for old flows with a stale modelRef.
  var videoModelID: String?
  static let agentVideoModel = "auto"
  var usesVideoModel: Bool { kind == .generateVideo && videoModelID != nil }
  var videoLabel: String {
    guard let videoModelID else { return videoMode.title }
    return videoModelID == Self.agentVideoModel ? "Agent decides" : videoModelID
  }
  var videoDurations: [Int] {
    guard let id = videoModelID else { return Array(1...300) }
    if id == Self.agentVideoModel { return Array(3...15) }
    return FilmVideoModel.durations(for: id)
  }
  var videoSeconds: Int { durationSeconds ?? (usesVideoModel ? 8 : 10) }
  var videoAspects: [String] { usesVideoModel ? ["16:9", "9:16"] : ["16:9", "9:16", "1:1", "4:5"] }
  var effectiveLocation: MediaGenerationLocation {
    kind == .generateVideo ? (usesVideoModel ? .cloud : .local) : generationLocation
  }

  var outputFormat: RewriteOutputFormat {
    get { RewriteOutputFormat(rawValue: outputFormatRaw ?? "") ?? .automatic }
    set { outputFormatRaw = newValue == .automatic ? nil : newValue.rawValue }
  }

  var videoMode: FilmStudioMode { filmStudioMode ?? .remotion }
  var videoAspect: String {
    if let aspectRatio { return aspectRatio }
    let preferred = branchPlatform?.defaultAspectRatio ?? "16:9"
    return videoAspects.contains(preferred) ? preferred : "9:16"
  }
  var generationLocation: MediaGenerationLocation
  var requiresReview: Bool
  var splitPlatforms: [PublishingPlatform]
  // Send Email step configuration (optional for backward compatibility with existing saved flows)
  var emailAccountID: UUID?
  var emailTo: String?
  var emailCc: String?
  var emailBcc: String?
  var emailSubject: String?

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
    outputFormatRaw: String? = nil,
    modelRef: ModelRef? = nil,
    preferredAccountID: UUID? = nil,
    durationSeconds: Int? = nil,
    aspectRatio: String? = nil,
    filmStudioMode: FilmStudioMode? = nil,
    videoModelID: String? = nil,
    generationLocation: MediaGenerationLocation = .cloud,
    requiresReview: Bool = false,
    splitPlatforms: [PublishingPlatform] = [],
    emailAccountID: UUID? = nil,
    emailTo: String? = nil,
    emailCc: String? = nil,
    emailBcc: String? = nil,
    emailSubject: String? = nil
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
    self.outputFormatRaw = outputFormatRaw
    self.modelRef = modelRef
    self.preferredAccountID = preferredAccountID
    self.durationSeconds = durationSeconds
    self.aspectRatio = aspectRatio
    self.filmStudioMode = filmStudioMode
    self.videoModelID = videoModelID
    self.generationLocation = kind == .generateVideo && videoModelID == nil ? .local : generationLocation
    self.requiresReview = requiresReview
    self.splitPlatforms = splitPlatforms
    self.emailAccountID = emailAccountID
    self.emailTo = emailTo
    self.emailCc = emailCc
    self.emailBcc = emailBcc
    self.emailSubject = emailSubject
  }

  var isShared: Bool {
    branchPlatform == nil && kind != .splitByPlatform
  }

  var displayLabel: String {
    if kind == .translate, let code = targetLanguageCode {
      let langName = Language.named(code: code).name
      return "Translate → \(langName)"
    }
    if kind == .sendEmail, let to = emailTo?.trimmingCharacters(in: .whitespacesAndNewlines), !to.isEmpty {
      let first = to.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty }
      if let first {
        return "Send Email → \(first)"
      }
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
      outputFormatRaw ?? "",
      modelRef.map { "\($0.providerID.uuidString)/\($0.modelID)" } ?? "",
      durationSeconds.map(String.init) ?? "",
      aspectRatio ?? "",
      kind == .generateVideo ? (videoModelID.map { "video:\($0)" } ?? videoMode.rawValue) : generationLocation.rawValue,
      emailAccountID?.uuidString ?? "",
      emailTo ?? "",
      emailCc ?? "",
      emailBcc ?? "",
      emailSubject ?? "",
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
    for idx in shared.indices.dropFirst() {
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
