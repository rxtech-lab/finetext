import Foundation
import SwiftData

/// Reusable flow identity. Editing a flow produces a new `WorkflowVersion`; deleting hides it from selection
/// while keeping historical drafts, runs, and published posts intact.
@Model final class Workflow {
  var id = UUID()
  var name = ""
  var summary = ""
  var isStarter = false
  var isDeleted = false
  var currentVersionNumber = 1
  var createdAt = Date.now
  var updatedAt = Date.now
  var lastUsedAt: Date?
  var usageCount = 0
  @Relationship(deleteRule: .cascade, inverse: \WorkflowVersion.workflow) var versions: [WorkflowVersion] = []

  init(name: String, summary: String = "", isStarter: Bool = false) {
    self.name = name
    self.summary = summary
    self.isStarter = isStarter
  }

  var sortedVersions: [WorkflowVersion] {
    versions.sorted { $0.versionNumber > $1.versionNumber }
  }

  var currentVersion: WorkflowVersion? {
    versions.first { $0.versionNumber == currentVersionNumber } ?? sortedVersions.first
  }

  var targetPlatforms: [PublishingPlatform] {
    currentVersion?.targetPlatforms ?? []
  }

  var orderedStepSummary: String {
    currentVersion?.orderedStepSummary ?? "Original Text"
  }
}
