import Foundation
import SwiftData

enum StepExecutionState: String, CaseIterable, Codable, Hashable, Sendable {
  case waiting
  case running
  case needsReview
  case completed
  case interrupted
  case needsVerification
  case failed
  case skipped
  case outdated

  var displayName: String {
    switch self {
    case .waiting: "Waiting"
    case .running: "Running"
    case .needsReview: "Needs review"
    case .completed: "Completed"
    case .interrupted: "Interrupted"
    case .needsVerification: "Needs verification"
    case .failed: "Failed"
    case .skipped: "Skipped"
    case .outdated: "Outdated"
    }
  }

  var symbolName: String {
    switch self {
    case .waiting: "circle"
    case .running: "circle.dotted.circle"
    case .needsReview: "exclamationmark.circle.fill"
    case .completed: "checkmark.circle.fill"
    case .interrupted: "wifi.exclamationmark"
    case .needsVerification: "questionmark.circle.fill"
    case .failed: "xmark.circle.fill"
    case .skipped: "forward.circle"
    case .outdated: "arrow.triangle.2.circlepath.circle"
    }
  }

  var nextActionTitle: String {
    switch self {
    case .waiting: "Inspect Inputs"
    case .running: "Cancel"
    case .needsReview: "Inspect & Approve"
    case .completed: "Regenerate"
    case .interrupted: "Check Status"
    case .needsVerification: "Verify Status"
    case .failed: "Retry"
    case .skipped: "Restore Step"
    case .outdated: "Regenerate"
    }
  }
}

/// Keep over-limit drafts available for inspection without feeding them to later steps.
struct RewriteHistory: Codable, Sendable {
  let original: String
  let input: String?
  /// Retain the original word-limit key for saved histories.
  let limit: Int?
  var characterLimit: Int?
  var attempts: [String] = []
}

/// Where a loop stands. Saved after every pass so an interrupted run continues with the current one.
struct LoopProgress: Codable, Sendable {
  struct Pass: Codable, Sendable {
    let text: String
    var feedback: String?
  }
  /// The text before the first pass. A different source starts the loop over.
  let source: String
  /// The text the current pass starts from.
  var input: String
  var passes: [Pass] = []
  /// Why the loop ended.
  var outcome: String?
}

/// Persistent output, status, job recovery identifiers, and usage metadata for one step in a `WorkflowRun`.
@Model final class StepResult {
  var id = UUID()
  var runID = UUID()
  var stepID = UUID()
  var stepKindRaw = StepKind.originalText.rawValue
  var branchPlatformRaw: String?
  var stateRaw = StepExecutionState.waiting.rawValue
  var inputVersionHash = ""
  var configFingerprint = ""
  var outputText = ""
  /// Review metadata stays separate from text passed to other steps and Composer.
  var correctionMarkup: String?
  private var rewriteHistoryData: Data?
  var rewriteHistory: RewriteHistory? {
    get { rewriteHistoryData.flatMap { try? JSONDecoder().decode(RewriteHistory.self, from: $0) } }
    set { rewriteHistoryData = newValue.flatMap { try? JSONEncoder().encode($0) } }
  }
  private var loopData: Data?
  var loopProgress: LoopProgress? {
    get { loopData.flatMap { try? JSONDecoder().decode(LoopProgress.self, from: $0) } }
    set { loopData = newValue.flatMap { try? JSONEncoder().encode($0) } }
  }
  /// Comma-separated UUIDs of `MediaAsset` items generated or attached by this step.
  var outputMediaAssetIDsRaw = ""
  var errorMessage: String?
  var progressFraction: Double?
  var progressLabel: String?
  var startedAt: Date?
  var updatedAt = Date.now
  var completedAt: Date?
  // Film Studio recovery persistence
  var externalFilmID: String?
  var externalItemID: String?
  var externalJobID: String?
  var generationLocationRaw: String?
  // Per-step usage & cost
  var modelID: String?
  var costUSD: Double?
  var inputTokens: Int?
  var outputTokens: Int?
  var run: WorkflowRun?

  init(runID: UUID, step: WorkflowStepDefinition) {
    self.runID = runID
    self.stepID = step.id
    self.stepKindRaw = step.kind.rawValue
    self.branchPlatformRaw = step.branchPlatform?.rawValue
    self.configFingerprint = step.configurationFingerprint
    self.generationLocationRaw = step.effectiveLocation.rawValue
  }

  /// A cancelled replacement may be waiting with its last good output still attached.
  var hasSavedOutput: Bool {
    (completedAt != nil || state == .completed || state == .needsReview || state == .outdated)
      && (!outputText.isEmpty || !outputMediaAssetIDsRaw.isEmpty || correctionMarkup != nil)
  }

  func resetForRerun(preservingOutput: Bool = true) {
    let preserve = preservingOutput && hasSavedOutput
    if preserve && completedAt == nil { completedAt = updatedAt }
    state = .waiting
    if !preserve {
      inputVersionHash = ""
      outputText = ""
      outputMediaAssetIDs = []
      correctionMarkup = nil
      completedAt = nil
    }
    rewriteHistory = nil
    loopProgress = nil
    errorMessage = nil
    progressFraction = nil
    progressLabel = nil
    startedAt = nil
    externalFilmID = nil
    externalItemID = nil
    externalJobID = nil
    modelID = nil
    costUSD = nil
    inputTokens = nil
    outputTokens = nil
  }

  var offersRerun: Bool {
    [.completed, .failed, .outdated].contains(state)
      || (stepKind.canRefineOutput && hasSavedOutput && [.needsReview, .waiting].contains(state))
  }

  var state: StepExecutionState {
    get { StepExecutionState(rawValue: stateRaw) ?? .waiting }
    set { stateRaw = newValue.rawValue; updatedAt = .now }
  }

  var stepKind: StepKind {
    StepKind(rawValue: stepKindRaw) ?? .originalText
  }

  var branchPlatform: PublishingPlatform? {
    branchPlatformRaw.flatMap(PublishingPlatform.init(rawValue:))
  }

  var generationLocation: MediaGenerationLocation {
    generationLocationRaw.flatMap(MediaGenerationLocation.init(rawValue:)) ?? .cloud
  }

  var outputMediaAssetIDs: [UUID] {
    get {
      outputMediaAssetIDsRaw.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
    }
    set {
      outputMediaAssetIDsRaw = newValue.map(\.uuidString).joined(separator: ",")
    }
  }

  func inspectorMedia(from assets: [MediaAsset]) -> (mainVideo: MediaAsset?, other: [MediaAsset]) {
    let ids = outputMediaAssetIDs
    let outputIDs = Set(ids)
    let media = assets.filter { outputIDs.contains($0.id) }
    let isVideoStep = stepKind.outputType == .video
    guard isVideoStep || stepKind == .compose,
          let video = media.first(where: { $0.id == ids.last && $0.kind.isVideoCompatible }) else {
      return (nil, media)
    }

    // The video preview already includes its soundtrack. Keep the tracks in the saved result.
    let other = media.filter { asset in
      if isVideoStep && (asset.kind == .music || asset.kind == .narration) { return false }
      return asset.id != video.id
    }
    return (video, other)
  }
}
