import Foundation
import SwiftData

enum ClaimVerificationStatus: String, CaseIterable, Codable, Sendable {
  case supported
  case needsReview
  case conflicting
  case sourceUnavailable

  var displayName: String {
    switch self {
    case .supported: "Supported"
    case .needsReview: "Needs review"
    case .conflicting: "Conflicting evidence"
    case .sourceUnavailable: "Source unavailable"
    }
  }

  var symbolName: String {
    switch self {
    case .supported: "checkmark.circle.fill"
    case .needsReview: "exclamationmark.triangle.fill"
    case .conflicting: "questionmark.diamond.fill"
    case .sourceUnavailable: "link.badge.plus"
    }
  }

  var isWarning: Bool {
    self != .supported
  }
}

/// Source links, supporting passages, conflicts, and unresolved claim warnings carried through downstream steps.
@Model final class ResearchReference {
  var id = UUID()
  var runID = UUID()
  var stepID = UUID()
  var claimText = ""
  var statusRaw = ClaimVerificationStatus.supported.rawValue
  var summary = ""
  var sourceTitle = ""
  var sourceURL = ""
  var supportingPassage = ""
  var conflictingSourceTitle: String?
  var conflictingSourceURL: String?
  var conflictingPassage: String?
  var isResolved = false
  var introducedByRewrite = false
  var createdAt = Date.now

  init(
    runID: UUID,
    stepID: UUID,
    claimText: String,
    status: ClaimVerificationStatus,
    summary: String,
    sourceTitle: String = "",
    sourceURL: String = "",
    supportingPassage: String = ""
  ) {
    self.runID = runID
    self.stepID = stepID
    self.claimText = claimText
    self.statusRaw = status.rawValue
    self.summary = summary
    self.sourceTitle = sourceTitle
    self.sourceURL = sourceURL
    self.supportingPassage = supportingPassage
  }

  var status: ClaimVerificationStatus {
    get { ClaimVerificationStatus(rawValue: statusRaw) ?? .needsReview }
    set { statusRaw = newValue.rawValue }
  }

  var requiresAttention: Bool {
    status.isWarning && !isResolved
  }

  var payload: VerifiedClaimPayload {
    VerifiedClaimPayload(claimText: claimText, status: status, summary: summary, sourceTitle: sourceTitle,
                         sourceURL: sourceURL, supportingPassage: supportingPassage,
                         conflictingSourceTitle: conflictingSourceTitle, conflictingSourceURL: conflictingSourceURL,
                         conflictingPassage: conflictingPassage, introducedByRewrite: introducedByRewrite)
  }
}

extension WorkflowRun {
  func destinationStepIDs(for composition: PlatformComposition) -> Set<UUID> {
    let steps = activeSteps
    let destination = WorkflowGraphBuilder.destinations(for: composition.platform, in: steps)
      .first { $0.rewriteID == composition.rewriteStepID }
    return Set((steps.filter { $0.branchPlatform == nil } + (destination?.steps ?? [])).map(\.id))
  }

  func warningCount(for composition: PlatformComposition, references: [ResearchReference]) -> Int {
    let applicable = destinationStepIDs(for: composition)
    return references.filter { $0.runID == id && applicable.contains($0.stepID) && $0.requiresAttention }.count
  }
}
