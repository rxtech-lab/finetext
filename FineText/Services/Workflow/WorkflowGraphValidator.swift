import Foundation

enum WorkflowValidationError: LocalizedError, Equatable, Sendable {
  case circularConnection(stepTitles: [String])
  case invalidCaptionInput
  case invalidVideoInput
  case missingTranslationParts
  case missingVideoLanguage
  case invalidWordLimit
  case invalidLoop
  case missingDraftTarget
  case invalidPostStep
  case emptyWorkflow
  case missingStep(UUID)

  var errorDescription: String? {
    switch self {
    case .circularConnection(let titles):
      let path = titles.joined(separator: " → ")
      return "This flow contains a circular connection (\(path)). Remove the loop before running."
    case .invalidCaptionInput:
      return "Place Export Captions directly after Generate Video or Translate Video Project and use its output."
    case .invalidVideoInput:
      return "Place Translate Video Project directly after an editable Film Studio video and use its output."
    case .missingTranslationParts:
      return "Select at least one part of the video to translate."
    case .missingVideoLanguage:
      return "Choose a target language for Translate Video Project."
    case .invalidWordLimit:
      return "Enter a positive whole number for the word limit or leave it blank."
    case .invalidLoop:
      return "Choose where the loop starts and 2 to 10 passes. A loop repeats writing, check, review and Update Draft steps directly before it on the same card."
    case .missingDraftTarget:
      return "Choose which draft the Update Draft step should update."
    case .invalidPostStep:
      return "Place Compose Post on a platform card, after the steps whose outputs it uses. It can’t be a shared step."
    case .emptyWorkflow:
      return "Add at least one step before running this flow."
    case .missingStep(let id):
      return "Referenced step \(id.uuidString) is missing from the flow."
    }
  }
}

struct SplitMoveBranchImpact: Identifiable, Hashable, Sendable {
  var id: PublishingPlatform { platform }
  let platform: PublishingPlatform
  var includeStep: Bool
  let summary: String
}

struct SplitMovePreview: Sendable {
  let step: WorkflowStepDefinition
  let beforeRequestCount: Int
  let afterRequestCount: Int
  let affectedBranches: [PublishingPlatform]
  let branchImpacts: [SplitMoveBranchImpact]
}

struct ConsolidationCheck: Sendable {
  let canConsolidate: Bool
  let differences: [String]
  let branchStepIDs: [UUID]
  let canonicalStep: WorkflowStepDefinition?
}

/// Validates workflow DAGs, computes downstream invalidation, and safely moves steps across `Split by Platform`.
enum WorkflowGraphValidator {
  /// Returns topologically sorted step IDs or throws `circularConnection` when any cycle exists.
  static func topologicalOrder(
    steps: [WorkflowStepDefinition],
    edges: [WorkflowEdge]
  ) throws -> [UUID] {
    guard !steps.isEmpty else { throw WorkflowValidationError.emptyWorkflow }
    if steps.contains(where: { $0.kind == .rewrite && ($0.wordLimit ?? 1) < 1 }) {
      throw WorkflowValidationError.invalidWordLimit
    }
    let stepByID = Dictionary(uniqueKeysWithValues: steps.map { ($0.id, $0) })

    var inDegree: [UUID: Int] = Dictionary(uniqueKeysWithValues: steps.map { ($0.id, 0) })
    var adjacency: [UUID: [UUID]] = [:]

    for edge in edges {
      guard stepByID[edge.fromStepID] != nil else { throw WorkflowValidationError.missingStep(edge.fromStepID) }
      guard stepByID[edge.toStepID] != nil else { throw WorkflowValidationError.missingStep(edge.toStepID) }
      adjacency[edge.fromStepID, default: []].append(edge.toStepID)
      inDegree[edge.toStepID, default: 0] += 1
    }

    var queue = steps.filter { (inDegree[$0.id] ?? 0) == 0 }.map(\.id)
    var ordered: [UUID] = []

    while !queue.isEmpty {
      let current = queue.removeFirst()
      ordered.append(current)
      for next in adjacency[current] ?? [] {
        inDegree[next, default: 0] -= 1
        if inDegree[next] == 0 {
          queue.append(next)
        }
      }
    }

    if ordered.count != steps.count {
      let cyclicIDs = Set(steps.map(\.id)).subtracting(ordered)
      let names = steps.filter { cyclicIDs.contains($0.id) }.map(\.displayLabel)
      throw WorkflowValidationError.circularConnection(stepTitles: names)
    }

    for step in steps where step.kind == .loop {
      guard step.usesPreviousOutput, WorkflowStepDefinition.loopPassRange.contains(step.loopPasses),
            !WorkflowGraphBuilder.loopBody(of: step, in: steps).isEmpty else { throw WorkflowValidationError.invalidLoop }
    }
    if steps.contains(where: { $0.kind == .updateDraft && $0.updateTarget == .existing && $0.targetDraftID == nil }) {
      throw WorkflowValidationError.missingDraftTarget
    }

    for step in steps where step.kind == .composePost {
      guard let platform = step.branchPlatform,
            WorkflowGraphBuilder.posts(for: platform, in: steps).contains(where: { $0.composer?.id == step.id }) else {
        throw WorkflowValidationError.invalidPostStep
      }
    }
    for step in steps where step.kind == .exportCaptions {
      let parents = edges.filter { $0.toStepID == step.id }
      guard step.usesPreviousOutput, parents.count == 1, let parent = parents.first,
            stepByID[parent.fromStepID]?.kind.outputType == .video else {
        throw WorkflowValidationError.invalidCaptionInput
      }
    }
    for step in steps where step.kind == .translateVideo {
      guard !step.translatedParts.isEmpty else { throw WorkflowValidationError.missingTranslationParts }
      let parents = edges.filter { $0.toStepID == step.id }
      guard step.usesPreviousOutput, parents.count == 1, let parent = parents.first,
            stepByID[parent.fromStepID]?.isEditableVideo == true else {
        throw WorkflowValidationError.invalidVideoInput
      }
      guard Language.all.contains(where: { $0.code == step.targetLanguageCode }) else {
        throw WorkflowValidationError.missingVideoLanguage
      }
    }
    return ordered
  }

  /// Finds all steps reachable downstream from a modified step (so unrelated branches stay untouched).
  static func downstreamStepIDs(from rootStepID: UUID, edges: [WorkflowEdge]) -> Set<UUID> {
    var adjacency: [UUID: [UUID]] = [:]
    for edge in edges {
      adjacency[edge.fromStepID, default: []].append(edge.toStepID)
    }
    var visited = Set<UUID>()
    var stack = adjacency[rootStepID] ?? []
    while let node = stack.popLast() {
      if visited.insert(node).inserted {
        stack.append(contentsOf: adjacency[node] ?? [])
      }
    }
    return visited
  }

  /// Previews moving a shared step (e.g., Translate → Japanese) below `Split by Platform`.
  /// Every branch downstream of the split is affected (including branches that stop receiving the shared step).
  static func previewMoveBelowSplit(
    stepID: UUID,
    in steps: [WorkflowStepDefinition],
    selectedPlatforms: Set<PublishingPlatform>? = nil
  ) -> SplitMovePreview? {
    guard let step = steps.first(where: { $0.id == stepID && $0.branchPlatform == nil && $0.kind != .originalText && $0.kind != .splitByPlatform }),
          let split = steps.first(where: { $0.kind == .splitByPlatform }) else {
      return nil
    }
    let allBranches = split.splitPlatforms.isEmpty
      ? Array(Set(steps.compactMap(\.branchPlatform))).sorted { $0.rawValue < $1.rawValue }
      : split.splitPlatforms
    guard !allBranches.isEmpty else { return nil }

    let selected = selectedPlatforms ?? Set(allBranches)
    let impacts = allBranches.map { platform -> SplitMoveBranchImpact in
      let included = selected.contains(platform)
      let label: String
      if step.kind == .translate {
        let lang = step.targetLanguageCode.map { Language.named(code: $0).name } ?? "Target language"
        label = included ? lang : "Keep original language"
      } else {
        label = included ? "Run \(step.title) per branch" : "Omit from branch"
      }
      return SplitMoveBranchImpact(platform: platform, includeStep: included, summary: label)
    }

    return SplitMovePreview(
      step: step,
      beforeRequestCount: 1,
      afterRequestCount: impacts.filter(\.includeStep).count,
      affectedBranches: allBranches,
      branchImpacts: impacts
    )
  }

  /// Applies moving a shared step below the split, returning the updated step list and IDs of affected branch steps.
  static func applyMoveBelowSplit(
    stepID: UUID,
    in steps: [WorkflowStepDefinition],
    selectedPlatforms: Set<PublishingPlatform>
  ) -> (updatedSteps: [WorkflowStepDefinition], affectedStepIDs: Set<UUID>) {
    guard let moving = steps.first(where: { $0.id == stepID && $0.branchPlatform == nil }) else {
      return (steps, [])
    }

    var remaining = steps.filter { $0.id != stepID }
    // Renumber shared steps
    let shared = remaining.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    var renumbered: [WorkflowStepDefinition] = []
    for (idx, var s) in shared.enumerated() {
      s.orderIndex = idx
      renumbered.append(s)
    }

    let splitPlatforms = remaining.first(where: { $0.kind == .splitByPlatform })?.splitPlatforms ?? []
    let allPlatforms = Set(splitPlatforms).union(remaining.compactMap(\.branchPlatform)).union(selectedPlatforms)
    var affected = Set<UUID>()
    var copies: [PublishingPlatform: UUID] = [:]

    for platform in PublishingPlatform.allCases where allPlatforms.contains(platform) {
      var branch = remaining.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
      // Every branch downstream of the removed shared step has changed input
      affected.formUnion(branch.map(\.id))

      if selectedPlatforms.contains(platform) {
        var copy = moving
        copy.id = UUID()
        copy.branchPlatform = platform
        copy.orderIndex = 0
        branch.insert(copy, at: 0)
        affected.insert(copy.id)
        copies[platform] = copy.id
      }

      for (idx, var b) in branch.enumerated() {
        b.orderIndex = idx
        renumbered.append(b)
      }
    }

    remaining = renumbered
    for (platform, copy) in copies { remaining.replacePostSources([stepID: copy], for: platform) }
    return (remaining, affected)
  }

  /// Checks whether per-branch steps of a given kind (e.g., Translate) can be safely consolidated above Split.
  static func checkConsolidationAboveSplit(
    kind: StepKind,
    in steps: [WorkflowStepDefinition]
  ) -> ConsolidationCheck {
    let splitPlatforms = steps.first(where: { $0.kind == .splitByPlatform })?.splitPlatforms
      ?? Array(Set(steps.compactMap(\.branchPlatform)))
    guard !splitPlatforms.isEmpty else {
      return ConsolidationCheck(canConsolidate: false, differences: ["No platform branches found."], branchStepIDs: [], canonicalStep: nil)
    }

    var matchingSteps: [WorkflowStepDefinition] = []
    var differences: [String] = []

    for platform in splitPlatforms {
      let branch = steps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
      guard let step = branch.first(where: { $0.kind == kind }) else {
        differences.append("\(platform.displayName) does not have a \(kind.title) step.")
        continue
      }
      if step.orderIndex > 0 {
        let earlier = branch.prefix(while: { $0.id != step.id }).map(\.title).joined(separator: ", ")
        differences.append("\(platform.displayName) runs \(earlier) before \(kind.title), so inputs differ.")
      }
      matchingSteps.append(step)
    }

    if let first = matchingSteps.first {
      for other in matchingSteps.dropFirst() {
        if other.targetLanguageCode != first.targetLanguageCode {
          let a = first.targetLanguageCode ?? "original"
          let b = other.targetLanguageCode ?? "original"
          differences.append("Target language differs between \(first.branchPlatform?.displayName ?? "") (\(a)) and \(other.branchPlatform?.displayName ?? "") (\(b)).")
        }
        if other.instructions != first.instructions {
          differences.append("Instructions differ on \(other.branchPlatform?.displayName ?? "a branch").")
        }
        if other.modelRef != first.modelRef {
          differences.append("Model selection differs on \(other.branchPlatform?.displayName ?? "a branch").")
        }
      }
    }

    return ConsolidationCheck(
      canConsolidate: differences.isEmpty && !matchingSteps.isEmpty,
      differences: differences,
      branchStepIDs: matchingSteps.map(\.id),
      canonicalStep: matchingSteps.first
    )
  }

  /// Moves compatible per-branch steps back above `Split by Platform` as a single shared step.
  static func applyConsolidationAboveSplit(
    kind: StepKind,
    in steps: [WorkflowStepDefinition]
  ) -> [WorkflowStepDefinition]? {
    let check = checkConsolidationAboveSplit(kind: kind, in: steps)
    guard check.canConsolidate, var canonical = check.canonicalStep else { return nil }

    let removing = Set(check.branchStepIDs)
    var remaining = steps.filter { !removing.contains($0.id) }
    var shared = remaining.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    let splitIndex = shared.firstIndex(where: { $0.kind == .splitByPlatform }) ?? shared.count

    canonical.id = UUID()
    canonical.branchPlatform = nil
    shared.insert(canonical, at: splitIndex)

    var result: [WorkflowStepDefinition] = []
    for (idx, var s) in shared.enumerated() {
      s.orderIndex = idx
      result.append(s)
    }
    let platforms = Set(remaining.compactMap(\.branchPlatform))
    for platform in PublishingPlatform.allCases where platforms.contains(platform) {
      let branch = remaining.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
      for (idx, var b) in branch.enumerated() {
        b.orderIndex = idx
        result.append(b)
      }
    }
    remaining = result
    remaining.replacePostSources(Dictionary(uniqueKeysWithValues: removing.map { ($0, canonical.id) }))
    return remaining
  }

  /// Determines translation timing metadata for a specific platform branch (used in Published & Insights).
  static func translationTiming(
    for platform: PublishingPlatform,
    in steps: [WorkflowStepDefinition]
  ) -> TranslationTiming {
    let hasSharedTranslation = steps.contains { $0.branchPlatform == nil && $0.kind.isTranslation }
    let branch = steps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
    let branchTranslateIndex = branch.firstIndex { $0.kind.isTranslation }
    let branchRewriteIndex = branch.firstIndex { $0.kind == .rewrite || $0.kind == .generateNarrative }

    if hasSharedTranslation && branchTranslateIndex != nil {
      return .mixed
    }
    if hasSharedTranslation {
      return .translateFirst
    }
    if let tIdx = branchTranslateIndex {
      if let rIdx = branchRewriteIndex, rIdx < tIdx {
        return .rewriteFirst
      }
      return .translateFirst
    }
    return .none
  }
}
