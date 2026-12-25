import Foundation
import SwiftData

enum InsightModelMode: String, CaseIterable, Codable, Identifiable, Sendable {
  case local
  case cloud

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .local: "Local on Mac"
    case .cloud: "Cloud Model"
    }
  }
}

struct InsightGroupComparison: Codable, Hashable, Identifiable, Sendable {
  var id = UUID()
  var groupName: String
  var postCount: Int
  var metricLabel: String
  var medianValue: Double
  var formattedValue: String
}

struct InsightExclusionReason: Codable, Hashable, Identifiable, Sendable {
  var id = UUID()
  var count: Int
  var reason: String
}

/// A report the default agent wrote about one post or draft, or an earlier comparison with an optional proposed flow revision.
@Model final class InsightReport {
  var id = UUID()
  /// Existing reports have no draft filter and appear under All Drafts.
  var draftID: UUID?
  var conversationID: UUID?
  /// Nil for comparisons across posts.
  var postID: UUID?
  /// An Insights comparison may also be filtered by draftID. Only these reports follow the draft.
  var isDraftReport = false
  var updatedAt: Date?
  var lastWrittenAt: Date { updatedAt ?? createdAt }
  var dashboardData: Data?
  var generationError: String?
  var dashboard: InsightDashboard? {
    dashboardData.flatMap { try? JSONDecoder().decode(InsightDashboard.self, from: $0) }
  }
  var question = ""
  var scopeSummary = ""
  var modelModeRaw = InsightModelMode.local.rawValue
  var modelName = "Local Statistical + On-Device Model"
  var findingHeadline = ""
  var findingDetails = ""
  var groupComparisonsData = Data()
  var comparablePostCount = 0
  var excludedPostCount = 0
  var exclusionReasonsData = Data()
  var supportingPostIDsRaw = ""
  var excludedPostIDsRaw = ""
  var caveatText = ""
  var suggestedWorkflowID: UUID?
  var suggestedWorkflowName: String?
  var suggestedBaseVersion: Int?
  var suggestedStepID: UUID?
  var suggestedStepTitle: String?
  var oldInstruction: String?
  var newInstruction: String?
  var appliedVersionNumber: Int?
  var createdAt = Date.now

  init(
    question: String,
    scopeSummary: String,
    modelMode: InsightModelMode,
    modelName: String,
    findingHeadline: String,
    findingDetails: String,
    comparisons: [InsightGroupComparison],
    comparablePostCount: Int,
    excludedPostCount: Int,
    exclusionReasons: [InsightExclusionReason],
    supportingPostIDs: [UUID],
    excludedPostIDs: [UUID],
    caveatText: String
  ) {
    self.question = question
    self.scopeSummary = scopeSummary
    self.modelModeRaw = modelMode.rawValue
    self.modelName = modelName
    self.findingHeadline = findingHeadline
    self.findingDetails = findingDetails
    self.groupComparisonsData = (try? JSONEncoder().encode(comparisons)) ?? Data()
    self.comparablePostCount = comparablePostCount
    self.excludedPostCount = excludedPostCount
    self.exclusionReasonsData = (try? JSONEncoder().encode(exclusionReasons)) ?? Data()
    self.supportingPostIDsRaw = supportingPostIDs.map(\.uuidString).joined(separator: ",")
    self.excludedPostIDsRaw = excludedPostIDs.map(\.uuidString).joined(separator: ",")
    self.caveatText = caveatText
  }

  var modelMode: InsightModelMode {
    InsightModelMode(rawValue: modelModeRaw) ?? .local
  }

  var comparisons: [InsightGroupComparison] {
    (try? JSONDecoder().decode([InsightGroupComparison].self, from: groupComparisonsData)) ?? []
  }

  var exclusionReasons: [InsightExclusionReason] {
    (try? JSONDecoder().decode([InsightExclusionReason].self, from: exclusionReasonsData)) ?? []
  }

  var supportingPostIDs: [UUID] {
    supportingPostIDsRaw.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
  }

  var excludedPostIDs: [UUID] {
    excludedPostIDsRaw.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
  }

  var hasSuggestedRevision: Bool {
    suggestedWorkflowID != nil && newInstruction != nil
  }
}

/// The written part of a report. Earlier versions saved only an answer from the Insights chat.
struct InsightDashboard: Codable, Sendable {
  let title: String
  let answer: String
  /// JSON-rendered visuals, with the numbers they had when the report was written.
  var spec: AgentUISpec?
  /// Nil in reports from before these were written.
  var strengths: [PostProblem]?
  var problems: [PostProblem]?
  var suggestions: [PostSuggestion]?
}

/// A finding backed by a measured number when one is available.
struct PostProblem: Codable, Hashable, Sendable {
  let title: String
  let detail: String
  /// The measured number behind it, written by the app.
  let evidence: String?
}

/// A change the author, or the agent for them, can make.
struct PostSuggestion: Codable, Hashable, Sendable {
  enum Target: String, Codable, Sendable { case draft, flow, next }
  let target: Target
  let title: String
  let detail: String
}
