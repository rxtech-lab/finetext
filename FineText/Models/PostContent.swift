import Foundation

/// The step outputs that fill a post. A nil field follows the flow: the last text written
/// and the finished media.
struct PostContent: Codable, Hashable, Sendable {
  var title: UUID?
  var text: UUID?
  /// Steps in attachment order. An empty list keeps media off the post.
  var media: [UUID]?

  var isAutomatic: Bool { self == PostContent() }

  func replacing(_ ids: [UUID: UUID]) -> PostContent {
    PostContent(title: title.map { ids[$0] ?? $0 }, text: text.map { ids[$0] ?? $0 },
                media: media.map { $0.map { ids[$0] ?? $0 } })
  }

  /// Models often add quotes, a label or alternatives. A title is a single line.
  static func title(from text: String) -> String {
    let plain = PlatformFormattingPolicy.normalizeOutput(text, for: .plainText)
    var line = plain.components(separatedBy: .newlines).map(\.trimmed).first { !$0.isEmpty } ?? ""
    if line.lowercased().hasPrefix("title:") { line = String(line.dropFirst(6)).trimmed }
    for (open, close) in [("\"", "\""), ("“", "”"), ("「", "」")]
    where line.count > 2 && line.hasPrefix(open) && line.hasSuffix(close) {
      line = String(line.dropFirst().dropLast()).trimmed
    }
    return line
  }
}

extension PublishingPlatform {
  /// The published post has a title separate from its text.
  var usesTitle: Bool { self == .youtube }
  var textLabel: String { self == .youtube ? "Description" : "Caption" }
}

extension StepKind {
  var writesText: Bool {
    switch self {
    case .review, .sendEmail, .updateDraft, .loop: false
    case .translateVideo: true
    default: outputType == .text || isWritingCheck
    }
  }

  /// Posts can attach pictures and video, including those already in the draft.
  /// Voice and music reach a post through a rendered video.
  var makesPostMedia: Bool {
    self == .originalText || self == .generateImage || self == .compose || outputType == .video
  }
}

extension [WorkflowStepDefinition] {
  /// Keeps post content and loop starts attached when steps are copied or moved to another card.
  mutating func replacePostSources(_ ids: [UUID: UUID], for platform: PublishingPlatform? = nil) {
    for index in indices {
      if platform == nil || self[index].branchPlatform == platform {
        self[index].postContent = self[index].postContent?.replacing(ids)
        self[index].loopStartID = self[index].loopStartID.map { ids[$0] ?? $0 }
      }
      self[index].platformContent = self[index].platformContent.map { contents in
        Dictionary(uniqueKeysWithValues: contents.map { key, content in
          (key, platform == nil || platform?.rawValue == key ? content.replacing(ids) : content)
        })
      }
    }
  }
}

/// A post's content choices resolved against the steps that can reach it.
struct PostPlan {
  let destination: WorkflowGraphBuilder.Destination
  let content: PostContent
  /// Shared steps followed by the steps on the post's card.
  let steps: [WorkflowStepDefinition]

  var textSteps: [WorkflowStepDefinition] { steps.filter(\.kind.writesText) }
  var mediaSteps: [WorkflowStepDefinition] { steps.filter(\.kind.makesPostMedia) }

  /// Nil when the step was removed or belongs to another post.
  func textStep(_ id: UUID?) -> WorkflowStepDefinition? {
    guard let id else { return nil }
    return textSteps.first { $0.id == id }
  }

  var title: WorkflowStepDefinition? { textStep(content.title) }
  var chosenText: WorkflowStepDefinition? { textStep(content.text) }
  var automaticText: WorkflowStepDefinition? {
    let reserved = reservedIDs
    return textSteps.last { !reserved.contains($0.id) }
  }
  var text: WorkflowStepDefinition? { chosenText ?? automaticText }

  /// Nil follows the flow. Deleted steps don't turn a choice into “no media”.
  var chosenMedia: [WorkflowStepDefinition]? {
    guard let ids = content.media else { return nil }
    let found = ids.compactMap { id in mediaSteps.first { $0.id == id } }
    return found.isEmpty && !ids.isEmpty ? nil : found
  }

  /// Text that must never stand in for the caption: titles and alternate versions.
  var reservedIDs: Set<UUID> {
    Set(steps.filter { step in
      step.isPostPart == true
        || (step.id == title?.id && step.id != destination.rewrite?.id && step.kind != .originalText)
    }.map(\.id))
  }
}

extension WorkflowGraphBuilder {
  static func postPlan(for destination: Destination, platform: PublishingPlatform,
                       in steps: [WorkflowStepDefinition]) -> PostPlan {
    let shared = steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    let local = destination.publishingSteps.last { $0.postContent != nil }?.postContent
    var content = local ?? shared.first { $0.kind == .splitByPlatform }?.platformContent?[platform.rawValue] ?? PostContent()
    let path = shared + destination.steps
    if platform == .youtube, local == nil {
      // A split may select the original video's localized fields. Resolve the
      // corresponding language on this post, never another video's outputs.
      func field(_ id: UUID?, preset: String) -> UUID? {
        if let id, path.contains(where: { $0.id == id }) { return id }
        let source = steps.first { $0.id == id }
        guard id == nil || source?.presetID == preset else { return id }
        return destination.publishingSteps.last {
          $0.isPostPart == true && $0.presetID == preset &&
            (source == nil || $0.targetLanguageCode == source?.targetLanguageCode)
        }?.id ?? id
      }
      if destination.publishingSteps.contains(where: { $0.isPostPart == true && $0.presetID == "youtubeDescription" }) {
        content.title = field(content.title, preset: "youtubeTitle")
        content.text = field(content.text, preset: "youtubeDescription")
      }
    }
    return PostPlan(destination: destination, content: content, steps: path)
  }

  static func postPlan(platform: PublishingPlatform, rewriteID: UUID?, in steps: [WorkflowStepDefinition]) -> PostPlan? {
    destinations(for: platform, in: steps).first { $0.rewriteID == rewriteID }
      .map { postPlan(for: $0, platform: platform, in: steps) }
  }

  static func postPlan(for branch: Branch, in steps: [WorkflowStepDefinition]) -> PostPlan? {
    branch.isPrefix ? nil : postPlan(platform: branch.platform, rewriteID: branch.id.rewriteID, in: steps)
  }

  static func setPostContent(_ content: PostContent, for branch: Branch, in steps: inout [WorkflowStepDefinition]) {
    guard let destination = postPlan(for: branch, in: steps)?.destination else { return }
    let owned = Set(destination.publishingSteps.map(\.id))
    for index in steps.indices where owned.contains(steps[index].id) { steps[index].postContent = nil }
    if let index = steps.firstIndex(where: { $0.id == destination.rewriteID }) {
      // Saved even when automatic, so it doesn't fall back to the platform's choices.
      steps[index].postContent = content
    } else if let index = steps.firstIndex(where: { $0.kind == .splitByPlatform }) {
      steps[index].setPlatformContent(content.isAutomatic ? nil : content, for: branch.platform)
    } else if let index = steps.firstIndex(where: { $0.id == destination.publishingSteps.last?.id }) {
      steps[index].postContent = content
    }
  }
}

/// What each step of a run produced, without the text and media it only passed along.
struct RunOutputs {
  let run: WorkflowRun
  let steps: [WorkflowStepDefinition]
  private let parents: [UUID: [UUID]]

  init(_ run: WorkflowRun) {
    self.run = run
    steps = run.frozenSteps
    parents = Dictionary(grouping: run.frozenEdges, by: \.toStepID).mapValues { $0.map(\.fromStepID) }
  }

  func text(of id: UUID) -> String? {
    guard let result = run.result(for: id), result.state == .completed, !result.outputText.trimmed.isEmpty else { return nil }
    return result.outputText
  }

  /// Media steps repeat the text they were given. Follow it back to the step that wrote it.
  func author(of id: UUID) -> UUID {
    guard let step = steps.first(where: { $0.id == id }), !step.kind.writesText,
          let parent = parents[id]?.first, let text = run.result(for: id)?.outputText,
          text == run.result(for: parent)?.outputText else { return id }
    return author(of: parent)
  }

  /// Completed steps with text of their own.
  func writers(in steps: [WorkflowStepDefinition]) -> [WorkflowStepDefinition] {
    steps.filter { text(of: $0.id) != nil && author(of: $0.id) == $0.id }
  }

  /// Every picture and video this step made, oldest first.
  func media(madeBy id: UUID, kinds: [UUID: MediaAssetKind]) -> [UUID] {
    guard let result = run.result(for: id) else { return [] }
    let inherited = Set((parents[id] ?? []).compactMap { run.result(for: $0) }.flatMap(\.outputMediaAssetIDs))
    return result.outputMediaAssetIDs.filter { asset in
      guard !inherited.contains(asset), let kind = kinds[asset] else { return false }
      return kind == .image || kind.isVideoCompatible
    }
  }

  /// The finished files to attach from a step. A video step's clips and frames lead up to its last video.
  func postMedia(from step: WorkflowStepDefinition, kinds: [UUID: MediaAssetKind]) -> [UUID] {
    guard let result = run.result(for: step.id), result.state == .completed else { return [] }
    var files = media(madeBy: step.id, kinds: kinds)
    if files.isEmpty && step.kind == .compose {
      // Compose without a renderable video passes its input to the post.
      files = result.outputMediaAssetIDs.filter { kinds[$0] == .image || kinds[$0]?.isVideoCompatible == true }
    }
    if step.kind != .generateImage, step.kind != .originalText, let video = files.last(where: { kinds[$0]?.isVideoCompatible == true }) { return [video] }
    return files
  }
}
