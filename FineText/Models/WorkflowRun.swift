import Foundation
import SwiftData

enum WorkflowRunStatus: String, CaseIterable, Codable, Sendable {
  case idle
  case running
  case paused
  case stopped
  case needsReview
  case completed
  case interrupted
  case failed

  var displayName: String {
    switch self {
    case .idle: "Ready"
    case .running: "Running"
    case .paused: "Paused"
    case .stopped: "Stopped"
    case .needsReview: "Needs Review"
    case .completed: "Completed"
    case .interrupted: "Interrupted"
    case .failed: "Failed"
    }
  }
}

/// One execution of a saved or temporarily customized workflow, freezing the exact steps & edges used.
@Model final class WorkflowRun {
  var id = UUID()
  var draftID = UUID()
  var workflowID: UUID?
  var workflowName = ""
  var workflowVersionNumber = 1
  var frozenStepsData = Data()
  var frozenEdgesData = Data()
  var enabledPlatformsRaw = ""
  var statusRaw = WorkflowRunStatus.idle.rawValue
  var createdAt = Date.now
  var updatedAt = Date.now
  var completedAt: Date?
  @Relationship(deleteRule: .cascade, inverse: \StepResult.run) var stepResults: [StepResult] = []

  init(
    draftID: UUID,
    workflowID: UUID?,
    workflowName: String,
    workflowVersionNumber: Int,
    steps: [WorkflowStepDefinition],
    edges: [WorkflowEdge],
    enabledPlatforms: [PublishingPlatform]
  ) {
    self.draftID = draftID
    self.workflowID = workflowID
    self.workflowName = workflowName
    self.workflowVersionNumber = workflowVersionNumber
    self.frozenStepsData = (try? JSONEncoder().encode(steps)) ?? Data()
    self.frozenEdgesData = (try? JSONEncoder().encode(edges)) ?? Data()
    self.enabledPlatformsRaw = enabledPlatforms.map(\.rawValue).joined(separator: ",")
  }

  var status: WorkflowRunStatus {
    get { WorkflowRunStatus(rawValue: statusRaw) ?? .idle }
    set { statusRaw = newValue.rawValue }
  }

  var frozenSteps: [WorkflowStepDefinition] {
    get { (try? JSONDecoder().decode([WorkflowStepDefinition].self, from: frozenStepsData)) ?? [] }
    set { frozenStepsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
  }

  var frozenEdges: [WorkflowEdge] {
    get { (try? JSONDecoder().decode([WorkflowEdge].self, from: frozenEdgesData)) ?? [] }
    set { frozenEdgesData = (try? JSONEncoder().encode(newValue)) ?? Data() }
  }

  var enabledPlatforms: [PublishingPlatform] {
    enabledPlatformsRaw.split(separator: ",").compactMap { PublishingPlatform(rawValue: String($0)) }
  }

  func result(for stepID: UUID) -> StepResult? {
    stepResults.first { $0.stepID == stepID }
  }

  var retryableFailures: [StepResult] {
    stepResults.filter { $0.state == .failed && canRerunStep($0.stepID) }
  }

  enum SavedRunAvailability {
    case unavailable, confirmVersion, ready
  }

  /// A newer flow can coexist with the frozen steps of an unfinished run.
  func savedRunAvailability(
    currentVersion: Int, hasUnsavedChanges: Bool, isExecuting: Bool, storageHealth: StorageHealth
  ) -> SavedRunAvailability {
    guard !isExecuting, storageHealth.isPersistent else { return .unavailable }
    return hasUnsavedChanges || workflowVersionNumber != currentVersion ? .confirmVersion : .ready
  }

  /// Reruns start with saved input and never restart earlier prerequisites.
  func canRerunStep(_ id: UUID) -> Bool {
    guard let target = result(for: id), activeSteps.contains(where: { $0.id == id }),
          target.state != .running else { return false }
    if target.state == .needsVerification || target.state == .interrupted {
      guard target.stepKind != .sendEmail,
            target.externalJobID != nil || target.generationLocation == .local else { return false }
    }
    return frozenEdges.filter { $0.toStepID == id }.allSatisfy { edge in
      result(for: edge.fromStepID)?.state == .completed
    }
  }

  var completedStepCount: Int {
    stepResults.filter { $0.state == .completed }.count
  }

  var totalActiveStepCount: Int {
    activeSteps.count
  }

  var activeSteps: [WorkflowStepDefinition] {
    let enabled = Set(enabledPlatforms)
    return frozenSteps.filter { step in
      guard let platform = step.branchPlatform else { return true }
      return enabled.isEmpty || enabled.contains(platform)
    }
  }
}
