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
  /// CloudKit requires optional relationships. Use `versions`.
  @Relationship(deleteRule: .cascade, originalName: "versions", inverse: \WorkflowVersion.workflow)
  var storedVersions: [WorkflowVersion]?

  var versions: [WorkflowVersion] {
    get { storedVersions ?? [] }
    set { storedVersions = newValue }
  }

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

  func suggestedCopyName(in workflows: [Workflow]) -> String {
    let names = Set(workflows.map { $0.name.lowercased() })
    let original = name.replacingOccurrences(of: #" Copy( [0-9]+)?$"#, with: "", options: .regularExpression)
    let base = "\(original) Copy"
    var candidate = base
    var number = 2
    while names.contains(candidate.lowercased()) {
      candidate = "\(base) \(number)"
      number += 1
    }
    return candidate
  }

  func duplicate(named name: String, steps: [WorkflowStepDefinition]) throws -> Workflow {
    let copy = Workflow(name: name, summary: summary)
    var copiedSteps = steps
    var copies: [UUID: UUID] = [:]
    for index in copiedSteps.indices {
      let id = UUID()
      copies[copiedSteps[index].id] = id
      copiedSteps[index].id = id
    }
    copiedSteps.replacePostSources(copies)
    let edges = WorkflowGraphBuilder.deriveEdges(from: copiedSteps)
    _ = try WorkflowGraphValidator.topologicalOrder(steps: copiedSteps, edges: edges)
    copy.versions.append(WorkflowVersion(
      workflowID: copy.id, versionNumber: 1,
      changeNote: "Duplicated from \(self.name) v\(currentVersionNumber)", steps: copiedSteps, edges: edges
    ))
    return copy
  }

  var targetPlatforms: [PublishingPlatform] {
    currentVersion?.targetPlatforms ?? []
  }

  var orderedStepSummary: String {
    currentVersion?.orderedStepSummary ?? "Original Text"
  }
}
