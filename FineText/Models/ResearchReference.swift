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
}
