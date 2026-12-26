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
  case medium
  case flowcyBlog
  case gmail
  case outlook
  /// User-defined destinations share a split group. Each named rewrite owns its rules.
  case custom

  static var connectedPlatforms: [Self] { allCases.filter { $0 != .custom } }

  var id: String { rawValue }

  var isEmail: Bool {
    self == .gmail || self == .outlook
  }

  static var socialPlatforms: [PublishingPlatform] {
    connectedPlatforms.filter { !$0.isEmail }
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
    case .flowcyBlog: "Flowcy Blog"
    case .tiktok: "TikTok"
    case .medium: "Medium"
    case .gmail: "Gmail"
    case .outlook: "Outlook"
    case .custom: "Custom"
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
    case .flowcyBlog: "newspaper"
    case .tiktok: "music.note.tv"
    case .medium: "doc.richtext"
    case .gmail: "envelope.fill"
    case .outlook: "envelope.open.fill"
    case .custom: "slider.horizontal.3"
    }
  }

  var defaultPresetID: String {
    switch self {
    case .x: "x"
    case .threads: "threads"
    case .instagram: "instagram"
    case .facebook: "facebook"
    case .linkedin: "linkedin"
    case .youtube: "youtubeDescription"
    case .flowcyBlog: "blog"
    case .tiktok: "tiktok"
    case .medium: "medium"
    case .gmail, .outlook: "emailSend"
    case .custom: "custom"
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
    case .flowcyBlog: 150_000
    case .tiktok: 2200
    case .medium, .gmail, .outlook, .custom: nil
    }
  }

  var requiresVideo: Bool {
    self == .youtube
  }

  var requiresMedia: Bool {
    switch self {
    case .instagram, .youtube, .tiktok: true
    case .flowcyBlog, .x, .threads, .facebook, .linkedin, .medium, .gmail, .outlook, .custom: false
    }
  }

  var supportsCarousel: Bool {
    switch self {
    case .flowcyBlog, .threads, .instagram, .linkedin, .facebook, .x: true
    case .youtube, .tiktok, .medium, .gmail, .outlook, .custom: false
    }
  }

  var defaultAspectRatio: String {
    switch self {
    case .youtube: "16:9"
    case .tiktok: "9:16"
    case .instagram: "4:5"
    case .flowcyBlog, .x, .threads, .facebook, .linkedin, .medium, .gmail, .outlook, .custom: "16:9"
    }
  }

  var isMeteredAPI: Bool {
    self == .x
  }

  var supportsBrowserShare: Bool {
    switch self {
    case .x, .threads, .instagram, .facebook, .linkedin, .medium: true
    case .flowcyBlog, .youtube, .tiktok, .gmail, .outlook, .custom: false
    }
  }

  /// Whether this publishing destination natively renders Markdown syntax or requires plain text.
  var textFormat: PlatformTextFormat {
    switch self {
    case .flowcyBlog, .medium: .markdown
    case .x, .threads, .instagram, .facebook, .linkedin, .youtube, .tiktok, .gmail, .outlook, .custom:
      .plainText
    }
  }
}

enum RewriteWordLimit {
  static let maxAttempts = 5

  static func count(_ text: String) -> Int {
    // Use system word boundaries, including for languages without spaces.
    var count = 0
    text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) {
      _, _, _, _ in count += 1
    }
    return count
  }
}

/// The same destination rules drive both pickers and the prompt sent to the provider.
struct RewritePresets: Sendable {
  let choices: [PresetEntry]
  let selected: PresetEntry?
  let defaultTone: Tone
  private var customChoice: CustomPlatform?
  private var variantNames: [String: String] = [:]
  var isCustom: Bool { customChoice != nil }

  func label(for entry: PresetEntry) -> String {
    if entry.id == "x" { return "Short Post (280 characters)" }
    return variantNames[entry.id] ?? entry.title
  }

  init(custom: CustomPlatform, presetID: String?) {
    let choice = custom.choice(presetID)
    choices = custom.choices.map(\.entry)
    selected = choice.entry
    defaultTone = choice.tone ?? .natural
    customChoice = choice
    variantNames[custom.presetID] = "Default"
    for variant in custom.variants ?? [] { variantNames["custom-" + variant.id.uuidString] = variant.name }
  }

  init(platform: PublishingPlatform?, presetID: String?, catalog: PresetCatalog,
       bundled: [PresetEntry] = [], preferredTone: (Preset) -> Tone = { $0.defaultTone }) {
    var entries = catalog.entries.filter { $0.preset.presetKind == .rewrite }
    if let platform {
      let menuID = platform.isEmail ? "email" : platform.rawValue
      let menu = catalog.items.compactMap { node -> PresetMenu? in
        guard case .menu(let menu) = node, menu.id == menuID else { return nil }
        return menu
      }.first
      let defaultID = platform.defaultPresetID
      entries = entries.filter { $0.id == defaultID || menu?.contains($0.id) == true }
      // A cached catalog can predate support for this destination.
      if !entries.contains(where: { $0.id == defaultID }),
         let fallback = bundled.first(where: { $0.id == defaultID }) {
        entries.insert(fallback, at: 0)
      }
    }
    choices = entries
    selected = entries.first { $0.id == presetID } ?? entries.first { $0.id == platform?.defaultPresetID }
    defaultTone = selected.map { preferredTone($0.preset) } ?? .natural
  }

  func prompt(for text: String, platform: PublishingPlatform?, tone: Tone,
              format: PlatformTextFormat, instructions: String = "", targetLanguageCode: String? = nil,
              wordLimit: Int? = nil) -> String {
    let destination = customChoice?.name ?? platform?.displayName ?? "general publishing"
    var lines = ["Rewrite the text for \(destination).", "Tone: \(tone.rawValue) — \(tone.guidance)."]
    if let customChoice {
      lines.append("Platform guidelines:\n\(customChoice.guidelines)")
    } else if let selected {
      let preset = PresetSnapshot(selected)
      lines.append("\(preset.promptTitle) guidelines:\n\(preset.guidelines(tone: tone))")
      if platform?.isEmail == true {
        lines.append("Return only the email body. The sending step manages the subject separately.")
      }
    }
    if !instructions.trimmed.isEmpty { lines.append("Instructions: \(instructions)") }
    if platform != nil || targetLanguageCode != nil {
      lines.append(Language.outputInstruction(for: targetLanguageCode.map(Language.named(code:))))
    }
    lines.append(PlatformFormattingPolicy.promptInstruction(for: format, platformName: destination))
    if let wordLimit {
      lines.append("Use at most \(wordLimit) \(wordLimit == 1 ? "word" : "words") in the entire output, including headings and hashtags. This maximum overrides longer length suggestions. Condense the key facts into complete thoughts and respect any character limit too.")
    }
    lines.append("Preserve all factual claims accurately. Return only the finished text.\n\n\(text)")
    return lines.joined(separator: "\n")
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
  case captions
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

enum FilmModelCapability: String, Sendable {
  case video, music
}

// Film Studio routes synthesis by provider, independently of the writing model.
enum SpeechProvider: String, CaseIterable, Sendable {
  case gemini = "Gemini"
  case azure = "Azure"
}

struct FilmGenerationModel: Codable, Identifiable, Sendable {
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
  case translateVideo
  case exportCaptions
  case generateAudio
  case generateNarrative
  case generateNarration
  case generateMusic
  case splitByPlatform
  case compose
  case composePost
  case review
  case sendEmail
  case updateDraft
  case loop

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
    case .exportCaptions: "Export Captions"
    case .translateVideo: "Translate Video Project"
    case .generateAudio: "Generate Audio"
    case .generateNarrative: "Generate Narrative"
    case .generateNarration: "Generate Narration"
    case .generateMusic: "Generate Music"
    case .splitByPlatform: "Split by Platform"
    case .compose: "Compose"
    case .composePost: "Compose Post"
    case .review: "Review"
    case .sendEmail: "Send Email"
    case .updateDraft: "Update Draft"
    case .loop: "Loop"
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
    case .generateVideo: "Create a video with separate WebVTT and SRT caption files."
    case .exportCaptions: "Save soft captions as separate WebVTT or SRT files beside the video."
    case .translateVideo: "Copy the Film Studio project and choose what to translate in the copy. The original stays unchanged."
    case .generateAudio: "Creates a voiceover or instrumental track through Film Studio."
    case .generateNarrative: "Writes a story, script, or voiceover text."
    case .generateNarration: "Converts a script into spoken audio through Film Studio."
    case .generateMusic: "Creates background music through Film Studio."
    case .splitByPlatform: "Creates independent versions for selected destinations."
    case .compose: "Combines generated clips, narration and music into one finished video."
    case .composePost: "Adds a post to Composer from the outputs you choose. Platforms without this step add none."
    case .review: "Presents the finished content for approval."
    case .sendEmail: "Sends the step's text via a connected Gmail or Outlook account."
    case .updateDraft: "Saves the text to this draft, another draft or a new one, with any sources found."
    case .loop: "Repeats the steps before it until the text meets your goal."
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
    case .exportCaptions: "captions.bubble.fill"
    case .translateVideo: "captions.bubble"
    case .generateAudio: "waveform"
    case .generateNarrative: "text.book.closed"
    case .generateNarration: "mic.fill"
    case .generateMusic: "music.note"
    case .splitByPlatform: "arrow.triangle.branch"
    case .compose: "square.stack.3d.up"
    case .composePost: "paperplane"
    case .review: "checkmark.circle"
    case .sendEmail: "envelope.fill"
    case .updateDraft: "square.and.pencil"
    case .loop: "repeat"
    }
  }

  var category: StepCategory {
    switch self {
    case .findReferences, .factCheck, .grammarFix, .webCheck, .sourcePageCheck, .newsCheck, .referenceCheck, .translate, .rewrite, .humanize:
      return .text
    case .generateImage, .generateVideo, .translateVideo, .exportCaptions, .generateAudio, .generateNarrative, .generateNarration, .generateMusic:
      return .filmStudio
    case .originalText, .splitByPlatform, .compose, .composePost, .review, .sendEmail, .updateDraft, .loop:
      return .workflow
    }
  }

  var modelKind: ModelKind? {
    switch self {
    case .findReferences, .factCheck, .grammarFix, .webCheck, .sourcePageCheck, .newsCheck, .referenceCheck, .translate, .rewrite, .humanize, .generateNarrative, .translateVideo: .text
    case .generateImage: .image
    case .originalText, .splitByPlatform, .compose, .composePost, .review, .sendEmail, .updateDraft, .loop,
         .exportCaptions, .generateVideo, .generateAudio, .generateNarration, .generateMusic: nil
    }
  }

  var isTranslation: Bool { self == .translate || self == .translateVideo }
  var isAudioStep: Bool { self == .generateMusic || self == .generateAudio || self == .generateNarration }

  var requiresFilmStudio: Bool {
    switch self {
    case .generateVideo, .translateVideo, .generateNarration, .generateMusic, .generateAudio:
      return true
    default:
      return false
    }
  }

  var isPaidOrExternal: Bool {
    switch self {
    case .originalText, .splitByPlatform, .compose, .composePost, .review, .updateDraft, .exportCaptions:
      return false
    default:
      return true
    }
  }

  var outputType: StepDataType {
    switch self {
    case .originalText, .grammarFix, .translate, .rewrite, .humanize, .generateNarrative, .review, .sendEmail, .updateDraft, .loop:
      return .text
    case .findReferences, .factCheck, .webCheck, .sourcePageCheck, .newsCheck, .referenceCheck:
      return .references
    case .generateImage:
      return .image
    case .exportCaptions:
      return .captions
    case .generateVideo, .translateVideo:
      return .video
    case .generateAudio:
      return .audio
    case .generateNarration:
      return .narration
    case .generateMusic:
      return .music
    case .splitByPlatform, .compose, .composePost:
      return .composition
    }
  }

  var isWritingCheck: Bool { self == .grammarFix || outputType == .references }

  /// Loops never repeat paid media or a sent message.
  var canRepeat: Bool {
    category == .text || [.generateNarrative, .review, .updateDraft].contains(self)
  }

  var usesSearch: Bool {
    [.webCheck, .newsCheck, .referenceCheck, .findReferences].contains(self)
  }

  static var addableKinds: [StepKind] {
    allCases.filter { $0 != .originalText }
  }
}

/// Where an Update Draft step saves its text.
enum DraftUpdateTarget: String, CaseIterable, Codable, Sendable {
  case input, existing, new

  var title: String {
    switch self {
    case .input: "This draft"
    case .existing: "Another draft"
    case .new: "New draft"
    }
  }
}

struct FilmRenderSettings: Codable, Hashable, Sendable {
  static let resolutions = [720, 1080, 1440, 2160]
  static let frameRates = [24, 25, 30, 50, 60]
  var shortEdge: Int?
  var fps: Int?
  var exportCaptions: Bool?

  func dimensions(width: Int, height: Int) throws -> (Int, Int) {
    guard width > 0, height > 0, width <= 16384, height <= 16384,
          Self.frameRates.contains(fps ?? 30), Self.resolutions.contains(shortEdge ?? 1080) else {
      throw FilmStudioError.toolError("Check the video resolution and frame rate.")
    }
    guard let shortEdge else { return (width, height) }
    let scale = Double(shortEdge) / Double(min(width, height))
    func even(_ value: Int) -> Int { 2 * Int((Double(value) * scale / 2).rounded()) }
    guard max(even(width), even(height)) <= 8192 else {
      throw FilmStudioError.toolError("Choose a smaller resolution for this aspect ratio.")
    }
    return (even(width), even(height))
  }
}

enum CaptionFormat: String, Codable, CaseIterable, Sendable {
  case vtt, srt, both

  var title: String {
    switch self {
    case .vtt: "WebVTT (.vtt)"
    case .srt: "SubRip (.srt)"
    case .both: "WebVTT and SRT"
    }
  }

  var extensions: [String] { self == .both ? ["vtt", "srt"] : [rawValue] }
}

enum VideoTranslationPart: String, CaseIterable, Codable, Sendable {
  case remotion, captions, narration

  var title: String {
    switch self {
    case .remotion: "Remotion text"
    case .captions: "Captions (SRT)"
    case .narration: "Narration and script"
    }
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
  private var savedCaptionFormat: CaptionFormat?
  var captionFormat: CaptionFormat {
    get { savedCaptionFormat ?? .both }
    set { savedCaptionFormat = newValue }
  }
  var translationParts: Set<VideoTranslationPart>?
  var translatedParts: Set<VideoTranslationPart> { translationParts ?? Set(VideoTranslationPart.allCases) }
  var toneRaw: String?
  var presetID: String?
  var customPlatform: CustomPlatform?
  var customChoice: CustomPlatform? { customPlatform?.choice(presetID) }
  /// An optional ceiling for this rewrite, independent of the preset's character limit.
  var wordLimit: Int?

  mutating func selectRewritePreset(_ id: String?) {
    // Older copies of Multilingual Launch put the short-post limit in the instructions.
    if branchPlatform == .x, id != "x",
       instructions == "Summarize the update in a conversational tone under 280 characters." {
      instructions = StarterFlows.launchSummary
    }
    presetID = id
  }

  var outputFormatRaw: String?
  var modelRef: ModelRef?
  var preferredAccountID: UUID?
  /// A display name only. A rewrite's destination alias also controls post routing.
  private(set) var stepAlias: String?
  var destinationAlias: String?
  var publishURL: String?
  /// Step outputs used by this step's post. Usually saved on the rewrite that starts it.
  var postContent: PostContent?
  /// A rewrite for part of its post, such as the title, instead of another post.
  var isPostPart: Bool?
  var startsPost: Bool { kind == .rewrite && isPostPart != true }

  /// The name a Compose Post step gives its post. Nil uses the platform's name.
  var postName: String? {
    guard kind == .composePost else { return nil }
    return stepAlias ?? (title.trimmed.isEmpty || title == kind.title ? nil : title.trimmed)
  }

  mutating func setStepAlias(_ name: String) {
    stepAlias = name.trimmed.isEmpty ? nil : name.trimmed
  }

  var alias: String? {
    guard startsPost, branchPlatform != nil,
          let name = destinationAlias?.trimmed, !name.isEmpty else { return nil }
    return name
  }
  var durationSeconds: Int?
  var aspectRatio: String?
  // Older flow versions predate composition modes.
  var filmStudioMode: FilmStudioMode?
  /// Nil keeps existing editable compositions local, even for old flows with a stale modelRef.
  var videoModelID: String?
  // Nil preserves Film Studio defaults and the saved rewrite model in older flows.
  var musicModelID: String?
  var speechProvider: String?
  var agentChoosesNarrative: Bool?
  // Optional so saved workflows keep their legacy rendering and direct synthesis behavior.
  var agentMotion: Bool?
  /// Agent compositions only. Nil in older flows, so they never start paid generation on their own.
  var motionNarration: Bool?
  var motionMusic: Bool?
  var motion3D: Bool?
  var filmStudioImage: Bool?
  var audioIsMusic: Bool?
  var directAudioWithAgent: Bool?
  var renderSettings: FilmRenderSettings?
  var isMusic: Bool { kind == .generateMusic || (kind == .generateAudio && audioIsMusic == true) }
  var usesAudioAgent: Bool { directAudioWithAgent ?? (modelRef != nil) }
  var usesMotionAgent: Bool { kind == .generateVideo && videoModelID == nil && agentMotion == true }
  var includesNarration: Bool { usesMotionAgent && motionNarration == true }
  var includesMusic: Bool { usesMotionAgent && motionMusic == true }
  var includes3D: Bool { usesMotionAgent && motion3D == true }
  static let automaticModel = "auto"
  static let agentVideoModel = automaticModel
  var audioSelection: String? { isMusic ? musicModelID : speechProvider }
  var choosesAudioModel: Bool { kind.isAudioStep && audioSelection == Self.automaticModel }
  var exportsVideoCaptions: Bool {
    get { renderSettings?.exportCaptions ?? true }
    set {
      var settings = renderSettings ?? FilmRenderSettings()
      settings.exportCaptions = newValue
      renderSettings = settings
    }
  }
  var usesVideoModel: Bool { kind == .generateVideo && videoModelID != nil }
  var isEditableVideo: Bool { (kind == .generateVideo && !usesVideoModel) || kind == .translateVideo }
  var videoLabel: String {
    if kind == .translateVideo { return displayLabel }
    guard let videoModelID else { return usesMotionAgent ? "Agent composition" : videoMode.title }
    return videoModelID == Self.agentVideoModel ? "Agent decides" : videoModelID
  }
  var modelVideoDurations: [Int] {
    guard let id = videoModelID else { return [] }
    if id == Self.agentVideoModel { return Array(3...15) }
    return FilmGenerationModel.durations(for: id)
  }
  var supportsVideoDuration: Bool {
    usesVideoModel ? modelVideoDurations.contains(videoSeconds) : VideoLength.validSeconds.contains(videoSeconds)
  }
  var videoSeconds: Int {
    if let durationSeconds { return durationSeconds }
    if usesVideoModel { return 8 }
    // Preserve the old implicit duration for decoded flows that predate length selection.
    return lengthOverride == .auto ? 30 : 10
  }
  // Saved flows without a mode infer the preset from their original seconds.
  // Keep Custom selected even when the user types a preset duration.
  private var lengthOverride: VideoLength?
  var videoLength: VideoLength {
    get { lengthOverride ?? VideoLength(seconds: videoSeconds) }
    set {
      if lengthOverride == .auto && newValue != .auto && !usesMotionAgent { modelRef = nil }
      lengthOverride = newValue.seconds == nil ? newValue : nil
      durationSeconds = newValue == .custom ? videoSeconds : newValue.seconds
    }
  }
  var videoAspects: [String] { usesVideoModel ? ["16:9", "9:16"] : ["16:9", "9:16", "1:1", "4:5"] }
  var effectiveLocation: MediaGenerationLocation {
    if kind == .exportCaptions { return .local }
    return kind == .generateVideo ? (usesVideoModel ? .cloud : .local) : generationLocation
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
  /// Missing in older versions, which always consume the preceding output.
  var dependsOnPrevious: Bool?
  var usesPreviousOutput: Bool { dependsOnPrevious ?? true }
  var splitPlatforms: [PublishingPlatform]
  /// Names for destinations without a unique rewrite, including empty and media-only branches.
  var platformAliases: [String: String]?
  /// Post content for the same destinations.
  var platformContent: [String: PostContent]?

  mutating func setPlatformContent(_ content: PostContent?, for platform: PublishingPlatform) {
    var contents = platformContent ?? [:]
    contents[platform.rawValue] = content
    platformContent = contents.isEmpty ? nil : contents
  }

  mutating func setPlatformAlias(_ alias: String?, for platform: PublishingPlatform) {
    var names = platformAliases ?? [:]
    names[platform.rawValue] = alias
    platformAliases = names.isEmpty ? nil : names
  }
  // Update Draft. Nil updates the draft the flow runs on.
  var draftTarget: DraftUpdateTarget?
  var targetDraftID: UUID?
  var newDraftTitle: String?
  var updateTarget: DraftUpdateTarget { draftTarget ?? .input }

  // Loop. The steps from `loopStartID` to the loop run up to `loopPasses` times in total.
  static let loopPassRange = 2...10
  var loopStartID: UUID?
  var loopLimit: Int?
  var loopGoal: String?
  var loopPasses: Int { loopLimit ?? 3 }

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
    wordLimit: Int? = nil,
    outputFormatRaw: String? = nil,
    modelRef: ModelRef? = nil,
    preferredAccountID: UUID? = nil,
    durationSeconds: Int? = nil,
    aspectRatio: String? = nil,
    filmStudioMode: FilmStudioMode? = nil,
    videoModelID: String? = nil,
    generationLocation: MediaGenerationLocation = .cloud,
    requiresReview: Bool = false,
    dependsOnPrevious: Bool? = nil,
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
    self.wordLimit = wordLimit
    self.outputFormatRaw = outputFormatRaw
    self.modelRef = modelRef
    self.preferredAccountID = preferredAccountID
    self.durationSeconds = durationSeconds ?? (kind == .generateVideo && videoModelID == nil ? VideoLength.short.seconds : nil)
    self.aspectRatio = aspectRatio
    self.filmStudioMode = filmStudioMode
    self.videoModelID = videoModelID
    self.generationLocation = kind == .generateVideo && videoModelID == nil ? .local : generationLocation
    self.requiresReview = requiresReview
    self.dependsOnPrevious = dependsOnPrevious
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

  var displayLabel: String { stepAlias ?? defaultLabel }

  var defaultLabel: String {
    if let alias { return "Rewrite · \(alias)" }
    if kind == .updateDraft {
      switch updateTarget {
      case .input: return "Update Draft"
      case .existing: return "Update Another Draft"
      case .new: return "Create Draft"
      }
    }
    if kind == .loop { return "Loop up to \(loopPasses)×" }
    if kind.isTranslation, let code = targetLanguageCode {
      let langName = Language.named(code: code).name
      return kind == .translateVideo ? "Translate Video → \(langName)" : "Translate → \(langName)"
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
    let mode = videoModelID.map { "video:\($0)" } ?? videoMode.rawValue
    var values: [String] = [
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
      kind == .generateVideo ? mode : generationLocation.rawValue,
      emailAccountID?.uuidString ?? "",
      emailTo ?? "",
      emailCc ?? "",
      emailBcc ?? "",
      emailSubject ?? "",
    ]
    if kind == .exportCaptions { values.append(captionFormat.rawValue) }
    if kind == .composePost {
      // The chosen outputs and the name are all this step does. Rerunning it is free.
      let media = postContent?.media.map { $0.map(\.uuidString).joined(separator: ",") } ?? "auto"
      values += [postContent?.title?.uuidString ?? "", postContent?.text?.uuidString ?? "", media, postName ?? ""]
    }
    if kind == .translateVideo {
      values.append(translatedParts.map(\.rawValue).sorted().joined(separator: ","))
    }
    if kind == .updateDraft {
      values += [updateTarget.rawValue, targetDraftID?.uuidString ?? "", newDraftTitle ?? ""]
    }
    if kind == .loop {
      values += [loopStartID?.uuidString ?? "", String(loopPasses), loopGoal ?? ""]
    }
    if let choice = customChoice {
      values += [choice.presetID, choice.name, choice.guidelines, choice.tone?.rawValue ?? ""]
    }
    if kind == .rewrite, let wordLimit { values.append("words:\(wordLimit)") }
    if !usesPreviousOutput { values.append("independent") }
    if kind == .generateVideo && videoLength == .auto { values.append("autoLength") }
    if usesMotionAgent && videoLength == .custom { values.append("customTarget") }
    if usesMotionAgent { values.append("motion") }
    if includesNarration { values.append("motionNarration") }
    if includesMusic { values.append("motionMusic") }
    if includes3D { values.append("motion3D") }
    if filmStudioImage == true { values.append("filmImage") }
    if (isMusic || includesMusic), let musicModelID { values.append("musicModel:" + musicModelID) }
    if ((kind.isAudioStep && !isMusic) || includesNarration), let speechProvider { values.append("speech:" + speechProvider) }
    if kind == .generateNarrative && agentChoosesNarrative == true { values.append("chooseNarrative") }
    if audioIsMusic == true { values.append("music") }
    if kind.isAudioStep && usesAudioAgent { values.append("direction") }
    if let settings = renderSettings, settings != FilmRenderSettings() {
      values.append("render-\(settings.shortEdge ?? 0)-\(settings.fps ?? 0)-\(String(describing: settings.exportCaptions))")
    }
    return values.joined(separator: "|")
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
    get {
      var decoded = (try? JSONDecoder().decode([WorkflowStepDefinition].self, from: stepsData)) ?? []
      WorkflowGraphBuilder.resolvePostParts(in: &decoded)
      return decoded
    }
    set {
      stepsData = (try? JSONEncoder().encode(newValue)) ?? Data()
      edgesData = (try? JSONEncoder().encode(WorkflowGraphBuilder.deriveEdges(from: newValue))) ?? Data()
    }
  }

  var edges: [WorkflowEdge] {
    get {
      var decoded = (try? JSONDecoder().decode([WorkflowStepDefinition].self, from: stepsData)) ?? []
      if WorkflowGraphBuilder.resolvePostParts(in: &decoded) {
        return WorkflowGraphBuilder.deriveEdges(from: decoded)
      }
      return (try? JSONDecoder().decode([WorkflowEdge].self, from: edgesData)) ?? []
    }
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
      if let name = step.stepAlias {
        parts.append(name)
      } else if step.kind == .splitByPlatform {
        let count = targetPlatforms.count
        parts.append("Split: \(count) platform\(count == 1 ? "" : "s")")
      } else if step.kind == .translate, let code = step.targetLanguageCode {
        parts.append("Translate \(code.uppercased())")
      } else {
        parts.append([.translateVideo, .updateDraft, .loop].contains(step.kind) ? step.displayLabel : step.title)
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
  static func setAlias(_ name: String, for branch: Branch, in steps: inout [WorkflowStepDefinition]) {
    guard !branch.isPrefix else { return }
    let alias = name.trimmed.isEmpty ? nil : name.trimmed
    if let rewrite = branch.rewrite, branch.steps.filter(\.startsPost).count == 1 {
      guard let index = steps.firstIndex(where: { $0.id == rewrite.id }) else { return }
      steps[index].destinationAlias = alias
    } else if let index = steps.firstIndex(where: { $0.kind == .splitByPlatform }) {
      // Naming a sequential chain must not turn its rewrites into parallel posts.
      steps[index].setPlatformAlias(alias, for: branch.platform)
    }
  }

  static func removingBranch(_ branch: Branch, from steps: [WorkflowStepDefinition]) -> [WorkflowStepDefinition] {
    let platform = branch.platform
    let cards = branches(for: [platform], in: steps)
    guard !branch.isPrefix, let current = cards.first(where: { !$0.isPrefix && $0.id == branch.id }),
          current.steps.map(\.id) == branch.steps.map(\.id) else { return steps }

    // With siblings, the card owns only its rewrite and the steps following it.
    // The platform prefix and the split entry still feed the other destinations.
    if cards.count > 1 {
      let removedIDs = Set(current.steps.map(\.id))
      return steps.filter { !removedIDs.contains($0.id) }
    }
    var remaining = steps.filter { $0.branchPlatform != platform }
    for index in remaining.indices where remaining[index].kind == .splitByPlatform {
      remaining[index].splitPlatforms.removeAll { $0 == platform }
      remaining[index].setPlatformAlias(nil, for: platform)
      remaining[index].setPlatformContent(nil, for: platform)
    }
    if !remaining.contains(where: { $0.branchPlatform != nil || !$0.splitPlatforms.isEmpty }) {
      remaining.removeAll { $0.kind == .splitByPlatform }
    }
    return remaining
  }

  /// Older agents wrote localized title + description + compose sequences without
  /// marking their rewrites as parts of the post. Resolve these on a copy so opening
  /// a saved version never writes to the store. Explicitly separate posts win.
  @discardableResult
  static func resolvePostParts(in steps: inout [WorkflowStepDefinition]) -> Bool {
    guard steps.contains(where: { $0.branchPlatform == .youtube && $0.alias != nil }) else { return false }
    let lane = steps.indices.filter { steps[$0].branchPlatform == .youtube }
      .sorted { steps[$0].orderIndex < steps[$1].orderIndex }
    var changed = false
    for offset in lane.indices.dropFirst(2) where steps[lane[offset]].kind == .compose {
      let title = lane[offset - 2], description = lane[offset - 1]
      guard steps[title].kind == .rewrite, steps[title].presetID == "youtubeTitle",
            steps[description].kind == .rewrite, steps[description].presetID == "youtubeDescription",
            steps[title].targetLanguageCode == steps[description].targetLanguageCode,
            steps[title].alias == nil, steps[description].alias == nil,
            steps[title].isPostPart != false, steps[description].isPostPart != false else { continue }
      for index in [title, description] where steps[index].isPostPart == nil {
        steps[index].isPostPart = true
        changed = true
      }
    }
    return changed
  }

  /// Unnamed legacy pipelines stay sequential. Only a post's primary rewrite
  /// starts a new destination. Preparation before the first post can be shared.
  struct Destination {
    let rewriteID: UUID?
    let steps: [WorkflowStepDefinition]
    var platformAlias: String?
    var sharesPrefix = false
    /// The Compose Post step that fills this post. Nil for a card.
    var composer: WorkflowStepDefinition?
    var composerName: String?
    /// Matches `PlatformComposition.rewriteStepID`.
    var postID: UUID? { composer?.id ?? rewriteID }
    var alias: String? { composerName ?? rewrite?.alias ?? rewrite?.customChoice?.name ?? platformAlias }
    var rewrite: WorkflowStepDefinition? { steps.last(where: \.startsPost) }

    var composers: [WorkflowStepDefinition] { publishingSteps.filter { $0.kind == .composePost } }

    // A platform prefix can feed several posts. Its settings must not overwrite a sibling's account.
    var publishingSteps: ArraySlice<WorkflowStepDefinition> {
      guard sharesPrefix, let rewriteID else { return steps[...] }
      return steps.drop(while: { $0.id != rewriteID })
    }

    var preferredAccountID: UUID? {
      guard rewrite?.publishURL == nil else { return nil }
      if let composer { return composer.preferredAccountID }
      return publishingSteps.last { $0.preferredAccountID != nil }?.preferredAccountID
    }
  }

  static func destinations(for platform: PublishingPlatform, in steps: [WorkflowStepDefinition]) -> [Destination] {
    let branch = steps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
    guard branch.contains(where: { $0.alias != nil || ($0.startsPost && $0.customPlatform != nil) }) else {
      let name = steps.first { $0.kind == .splitByPlatform }?.platformAliases?[platform.rawValue]
      return [Destination(rewriteID: nil, steps: branch, platformAlias: name)]
    }
    let starts = branch.indices.filter { branch[$0].startsPost }
    var prefix = branch.prefix(starts[0])
    var posts: [Destination] = []
    // A finished, unnamed YouTube post before the named posts owns its video.
    // Sharing it would feed the original video into every short.
    if platform == .youtube, prefix.contains(where: { $0.kind == .compose }),
       prefix.contains(where: { $0.isPostPart == true && $0.presetID == "youtubeDescription" }) {
      let name = steps.first { $0.kind == .splitByPlatform }?.platformAliases?[platform.rawValue]
      posts.append(Destination(rewriteID: nil, steps: Array(prefix), platformAlias: name))
      prefix = []
    }
    for (start, end) in zip(starts, starts.dropFirst() + [branch.endIndex]) {
      posts.append(Destination(rewriteID: branch[start].id, steps: Array(prefix + branch[start..<end]),
                               sharesPrefix: starts.count > 1))
    }
    return posts
  }

  /// The posts a platform adds to Composer. Each Compose Post step makes one from the steps
  /// before it on its card. A card without the step makes none.
  static func posts(for platform: PublishingPlatform, in steps: [WorkflowStepDefinition]) -> [Destination] {
    destinations(for: platform, in: steps).flatMap { card -> [Destination] in
      let composers = card.composers
      return composers.enumerated().map { index, composer in
        var post = Destination(
          rewriteID: card.rewriteID,
          steps: card.steps.prefix { $0.id != composer.id }.filter { $0.kind != .composePost } + [composer],
          platformAlias: card.platformAlias, sharesPrefix: card.sharesPrefix)
        post.composer = composer
        post.composerName = composer.postName
          ?? (composers.count > 1 ? "\(card.alias ?? platform.displayName) \(index + 1)" : card.alias)
        return post
      }
    }
  }

  /// The steps behind a post in Composer. Older runs made one post per card, keyed by its rewrite.
  static func source(of postID: UUID?, for platform: PublishingPlatform, in steps: [WorkflowStepDefinition]) -> Destination? {
    posts(for: platform, in: steps).first { $0.postID == postID }
      ?? destinations(for: platform, in: steps).first { $0.rewriteID == postID }
  }

  /// Ends every card that has no post with a Compose Post step.
  static func addingComposePosts(to original: [WorkflowStepDefinition],
                                 for selected: Set<PublishingPlatform>? = nil) -> [WorkflowStepDefinition] {
    var steps = original
    var platforms = steps.first { $0.kind == .splitByPlatform }?.splitPlatforms ?? []
    for platform in steps.compactMap(\.branchPlatform) where !platforms.contains(platform) { platforms.append(platform) }
    for platform in platforms where selected?.contains(platform) ?? true {
      for card in destinations(for: platform, in: steps) where card.composers.isEmpty {
        let composer = WorkflowStepDefinition(kind: .composePost, branchPlatform: platform)
        var lane = steps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
        lane.insert(composer, at: lane.firstIndex { $0.id == card.steps.last?.id }.map { $0 + 1 } ?? lane.count)
        steps.append(composer)
        for (order, step) in lane.enumerated() {
          if let index = steps.firstIndex(where: { $0.id == step.id }) { steps[index].orderIndex = order }
        }
        prepareComposer(composer.id, in: &steps)
      }
    }
    return steps
  }

  /// A graph card owns each editable step exactly once, even when several
  /// destinations consume the same platform-specific preparation steps.
  struct Branch: Identifiable {
    struct ID: Hashable {
      let platform: PublishingPlatform
      let rewriteID: UUID?
    }
    let id: ID
    let steps: [WorkflowStepDefinition]
    let isPrefix: Bool
    var alias: String?
    var platform: PublishingPlatform { id.platform }
    var rewrite: WorkflowStepDefinition? { steps.last(where: \.startsPost) }
    var symbol: String { rewrite?.customPlatform?.icon ?? platform.symbolName }
    var title: String {
      if platform == .custom, let alias { return alias }
      if isPrefix { return "\(platform.displayName) · Shared" }
      guard let alias else { return platform.displayName }
      return "\(platform.displayName) · \(alias)"
    }
  }

  static func branches(for platforms: [PublishingPlatform], in steps: [WorkflowStepDefinition]) -> [Branch] {
    platforms.flatMap { platform -> [Branch] in
      let posts = destinations(for: platform, in: steps)
      var cards: [Branch] = []
      if let first = posts.first, first.rewriteID != nil, posts.count > 1 {
        let prefix = first.steps.prefix { $0.id != first.rewriteID }
        if !prefix.isEmpty {
          cards.append(Branch(id: .init(platform: platform, rewriteID: nil), steps: Array(prefix), isPrefix: true))
        }
      }
      for post in posts {
        cards.append(Branch(id: .init(platform: platform, rewriteID: post.rewriteID),
                            steps: posts.count > 1 ? Array(post.publishingSteps) : post.steps,
                            isPrefix: false, alias: post.alias))
      }
      return cards
    }
  }

  /// A split and the rewrite that starts a separate post are fixed boundaries.
  /// Both drag and keyboard/menu moves must stay inside one card.
  static func movableSteps(for step: WorkflowStepDefinition, in steps: [WorkflowStepDefinition]) -> [WorkflowStepDefinition] {
    if let platform = step.branchPlatform {
      let cards = branches(for: [platform], in: steps)
      guard let card = cards.first(where: { $0.steps.contains(where: { $0.id == step.id }) }) else { return [] }
      if cards.count > 1, let anchor = card.id.rewriteID {
        return card.steps.filter { $0.id != anchor }
      }
      return card.steps
    }
    let shared = steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    return shared.split { $0.kind == .originalText || $0.kind == .splitByPlatform }
      .first { group in group.contains { $0.id == step.id } }.map(Array.init) ?? []
  }

  static func reorderedGroup(moving id: UUID, to target: WorkflowStepDefinition,
                             in steps: [WorkflowStepDefinition]) -> [WorkflowStepDefinition]? {
    let movable = movableSteps(for: target, in: steps)
    guard id != target.id, movable.contains(where: { $0.id == id }),
          movable.contains(where: { $0.id == target.id }) else { return nil }
    var group = steps.filter { $0.branchPlatform == target.branchPlatform }.sorted { $0.orderIndex < $1.orderIndex }
    guard let from = group.firstIndex(where: { $0.id == id }),
          let to = group.firstIndex(where: { $0.id == target.id }) else { return nil }
    let moving = group.remove(at: from)
    group.insert(moving, at: to)
    for index in group.indices { group[index].orderIndex = index }
    return group
  }

  /// The steps a loop can start from: the unbroken chain of repeatable steps directly before it on its card.
  static func loopStarts(for loop: WorkflowStepDefinition, in steps: [WorkflowStepDefinition]) -> [WorkflowStepDefinition] {
    let lane: [WorkflowStepDefinition]
    if let platform = loop.branchPlatform {
      lane = branches(for: [platform], in: steps).first { $0.steps.contains { $0.id == loop.id } }?.steps ?? []
    } else {
      lane = steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    }
    var starts: [WorkflowStepDefinition] = []
    for step in lane.prefix(while: { $0.id != loop.id }).reversed() {
      guard step.kind.canRepeat else { break }
      starts.insert(step, at: 0)
      // A step that skips the previous output can begin a pass but not continue one.
      if !step.usesPreviousOutput { break }
    }
    return starts
  }

  /// The repeated steps in order, without the loop itself. Empty when the loop isn't set up.
  static func loopBody(of loop: WorkflowStepDefinition, in steps: [WorkflowStepDefinition]) -> [WorkflowStepDefinition] {
    let starts = loopStarts(for: loop, in: steps)
    return starts.firstIndex { $0.id == loop.loopStartID }.map { Array(starts[$0...]) } ?? []
  }

  /// Where one step reads its input, and which steps read its output.
  struct Connections {
    let input: WorkflowStepDefinition?
    /// The step that runs just before this one, whether or not its output is used.
    let previous: WorkflowStepDefinition?
    /// The input this step reads when it doesn't use the previous step.
    let start: WorkflowStepDefinition?
    let consumers: [WorkflowStepDefinition]

    var skipsPrevious: Bool { previous != nil && previous?.id != input?.id }
    /// Both choices lead to the same place for the first step after a starting point.
    var canChooseInput: Bool { previous != nil && previous?.kind != .originalText && previous?.id != start?.id }
  }

  static func connections(for step: WorkflowStepDefinition, in steps: [WorkflowStepDefinition]) -> Connections {
    func source(in edges: [WorkflowEdge]) -> WorkflowStepDefinition? {
      let id = edges.first { $0.toStepID == step.id }?.fromStepID
      return steps.first { $0.id == id }
    }
    let edges = deriveEdges(from: steps)
    let independent = steps.map { item in
      var item = item
      if item.id == step.id { item.dependsOnPrevious = false }
      return item
    }
    return Connections(
      input: source(in: edges),
      previous: source(in: deriveEdges(from: steps, orderOnly: true)),
      start: source(in: deriveEdges(from: independent)),
      consumers: edges.filter { $0.fromStepID == step.id }.compactMap { edge in steps.first { $0.id == edge.toStepID } }
    )
  }

  /// Input edges carry text, references and media. Order edges also link steps
  /// that start from the job input so that they run and rerun in display order.
  static func deriveEdges(from steps: [WorkflowStepDefinition], orderOnly: Bool = false) -> [WorkflowEdge] {
    let shared = steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    var edges: [WorkflowEdge] = []
    for idx in shared.indices.dropFirst() {
      let curr = shared[idx]
      let input = orderOnly || curr.usesPreviousOutput ? shared[idx - 1] : shared.first { $0.kind == .originalText }
      guard let prev = input else { continue }
      edges.append(WorkflowEdge(fromStepID: prev.id, toStepID: curr.id, dataType: prev.kind.outputType))
    }

    let splitAnchor = shared.first(where: { $0.kind == .splitByPlatform }) ?? shared.last
    let branchPlatforms = Set(steps.compactMap(\.branchPlatform))
    for platform in PublishingPlatform.allCases where branchPlatforms.contains(platform) {
      var connected = Set<UUID>()
      for destination in destinations(for: platform, in: steps) {
        var previous = splitAnchor
        for step in destination.steps {
          let input = orderOnly || step.usesPreviousOutput || step.kind == .composePost ? previous : splitAnchor
          if let parent = input, connected.insert(step.id).inserted {
            edges.append(WorkflowEdge(fromStepID: parent.id, toStepID: step.id, dataType: parent.kind.outputType))
          }
          // Later steps read past a Compose Post step, so adding one never changes their input.
          if step.kind != .composePost { previous = step }
        }
      }
    }
    return edges
  }
}

/// Rough lengths for rendered and agent-made videos. The agent treats them as targets.
enum VideoLength: String, Codable, CaseIterable, Identifiable, Sendable {
  case short, medium, long, auto, custom
  var id: Self { self }

  // Keep frame counts and caption milliseconds exactly representable in JSON and JavaScript.
  static let validSeconds = 1...(((1 << 53) - 1) / 1000)

  static func parse(_ input: String) -> Int? {
    let fields = input.trimmed.split(separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(fields.count) else { return nil }
    var total = 0
    for (index, field) in fields.enumerated() {
      guard field.allSatisfy(\.isNumber), let value = Int(field),
            index == 0 || value < 60, value <= validSeconds.upperBound else { return nil }
      total = total * 60 + value
      guard total <= validSeconds.upperBound else { return nil }
    }
    return validSeconds.contains(total) ? total : nil
  }

  static func formatted(_ seconds: Int) -> String {
    let minutes = seconds / 60
    let prefix = minutes < 60 ? String(minutes) : "\(minutes / 60):" + String(format: "%02d", minutes % 60)
    return prefix + String(format: ":%02d", seconds % 60)
  }

  var seconds: Int? {
    switch self {
    case .short: 30
    case .medium: 90
    case .long: 300
    case .auto, .custom: nil
    }
  }

  var title: String {
    switch self {
    case .short: String(localized: "Short")
    case .medium: String(localized: "Medium")
    case .long: String(localized: "Long")
    case .auto: String(localized: "Auto")
    case .custom: String(localized: "Custom")
    }
  }

  var detail: String? {
    guard let seconds else { return self == .auto ? String(localized: "Agent decides") : nil }
    if seconds < 60 { return "\(seconds)s" }
    if seconds.isMultiple(of: 60) { return "\(seconds / 60) min" }
    return Self.formatted(seconds)
  }

  init(seconds: Int) {
    self = Self.allCases.first { $0.seconds == seconds } ?? .custom
  }
}
