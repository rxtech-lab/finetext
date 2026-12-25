import Foundation

/// Each entry starts one post. The split lists each underlying platform only once.
struct FlowPlatform {
  let platform: PublishingPlatform
  var alias: String?
  var presetID: String?
  var instructions: String?

  struct InvalidDestination: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }

  func configure(_ step: inout WorkflowStepDefinition, library: [CustomPlatform],
                 previous: WorkflowStepDefinition? = nil) throws {
    if let alias, step.startsPost {
      step.destinationAlias = alias.trimmed.isEmpty ? nil : alias.trimmed
    } else {
      step.destinationAlias = previous?.alias
    }
    step.presetID = presetID ?? previous?.presetID
    guard platform == .custom else {
      if step.presetID?.hasPrefix("custom-") == true {
        throw InvalidDestination("Use platform custom for a custom preset_id.")
      }
      return
    }
    // A saved version keeps its own rules even after the library changes or the preset is removed.
    if let snapshot = previous?.customPlatform, step.presetID == previous?.presetID {
      step.customPlatform = snapshot
      return
    }
    guard let id = step.presetID,
          let custom = library.first(where: { $0.choices.contains { $0.presetID == id } }) else {
      throw InvalidDestination("Use a custom preset_id from list_workspace_state or create_custom_platform.")
    }
    step.customPlatform = custom
  }

  static func adding(_ destinations: [Self], to original: [WorkflowStepDefinition],
                     library: [CustomPlatform], languageCode: String? = nil,
                     translateBeforeSplit: Bool = false) throws -> [WorkflowStepDefinition] {
    var steps = original
    if steps.isEmpty { steps.append(.init(kind: .originalText, title: "Original text")) }
    let translation = languageCode.flatMap { code in
      code.isEmpty ? nil : WorkflowStepDefinition(kind: .translate, title: "Translate → \(Language.named(code: code).name)",
                                                orderIndex: steps.count, targetLanguageCode: code)
    }
    if translateBeforeSplit, let translation { steps.append(translation) }
    let split: Int
    if let index = steps.firstIndex(where: { $0.kind == .splitByPlatform }) {
      split = index
    } else {
      split = steps.endIndex
      let order = steps.filter { $0.branchPlatform == nil }.map(\.orderIndex).max() ?? -1
      steps.append(.init(kind: .splitByPlatform, title: "Split by platform", orderIndex: order + 1))
    }
    var platforms = steps[split].splitPlatforms
    for platform in steps.compactMap(\.branchPlatform) where !platforms.contains(platform) {
      platforms.append(platform)
    }
    for destination in destinations {
      let platform = destination.platform
      let branch = steps.filter { $0.branchPlatform == platform }
      let order = (branch.map(\.orderIndex).max() ?? -1) + 1
      var rewrite = WorkflowStepDefinition(kind: .rewrite, branchPlatform: platform, orderIndex: order,
        instructions: destination.instructions ?? (platform == .custom ? "" : "Adapt for \(platform.displayName)."))
      try destination.configure(&rewrite, library: library)
      if rewrite.presetID == nil { rewrite.presetID = platform.defaultPresetID }
      let previousCount = platforms.contains(platform)
        ? WorkflowGraphBuilder.destinations(for: platform, in: steps).count : 0
      if previousCount == 0 { platforms.append(platform) }
      steps.append(rewrite)
      WorkflowGraphBuilder.resolvePostParts(in: &steps)
      guard WorkflowGraphBuilder.destinations(for: platform, in: steps).count == previousCount + 1 else {
        throw InvalidDestination("Give each repeated \(platform.displayName) destination a distinct alias. Use steps to split an existing pipeline.")
      }
      if !translateBeforeSplit, var translation {
        translation.id = UUID()
        translation.branchPlatform = platform
        translation.orderIndex = order + 1
        steps.append(translation)
      }
    }
    steps[split].splitPlatforms = platforms
    try validate(steps)
    return steps
  }

  /// Use the editor's ownership rules, so shared preparation never appears in two posts.
  static func aliases(in steps: [WorkflowStepDefinition]) -> [UUID: String] {
    var result: [UUID: String] = [:]
    for platform in Set(steps.compactMap(\.branchPlatform)) {
      for card in WorkflowGraphBuilder.branches(for: [platform], in: steps) {
        guard let alias = card.alias else { continue }
        for step in card.steps { result[step.id] = alias }
      }
    }
    return result
  }

  /// Compile explicit assignments into the same ordered groups that the editor and engine use.
  /// Keep the platform prefix shared, each rewrite first, and its other steps in input order.
  static func route(_ assignments: [UUID: String], in steps: inout [WorkflowStepDefinition]) throws {
    WorkflowGraphBuilder.resolvePostParts(in: &steps)
    guard !assignments.isEmpty else { return }
    let assigned = steps.filter { assignments[$0.id] != nil }
    guard assigned.count == assignments.count, assigned.allSatisfy({ $0.branchPlatform != nil }) else {
      throw InvalidDestination("Choose platform step IDs from list_flows. Shared steps cannot have a destination alias.")
    }
    for platform in Set(assigned.compactMap(\.branchPlatform)) {
      let indices = steps.indices.filter { steps[$0].branchPlatform == platform }
      // A selected unnamed rewrite can supply part of a named post. Resolve it
      // before locating the cards, or the rewrite creates a spurious sibling.
      let names = Set(indices.compactMap { steps[$0].alias?.lowercased() })
      for index in indices {
        guard let name = assignments[steps[index].id], names.contains(name.lowercased()),
              steps[index].startsPost, steps[index].alias == nil, steps[index].customPlatform == nil else { continue }
        steps[index].isPostPart = true
      }
      let lane = indices.map { steps[$0] }.sorted { $0.orderIndex < $1.orderIndex }
      let cards = WorkflowGraphBuilder.branches(for: [platform], in: steps)
      // A media-only branch can be named without inserting an extra text generation step.
      if cards.count == 1, let card = cards.first,
         let name = card.alias ?? lane.compactMap({ assignments[$0.id] }).first {
        guard card.rewrite != nil || steps.contains(where: { $0.kind == .splitByPlatform }) else {
          throw InvalidDestination("Include splitByPlatform to name a media-only branch.")
        }
        guard lane.compactMap({ assignments[$0.id] }).allSatisfy({ $0.lowercased() == name.lowercased() }) else {
          throw InvalidDestination("Add a separate named rewrite for each \(platform.displayName) post.")
        }
        if card.alias == nil { WorkflowGraphBuilder.setAlias(name, for: card, in: &steps) }
        continue
      }
      var owners: [UUID: Int] = [:]
      for (index, card) in cards.enumerated() {
        for step in card.steps { owners[step.id] = index }
      }
      var groups = Array(repeating: [WorkflowStepDefinition](), count: cards.count)
      for step in lane {
        guard var owner = owners[step.id] else { throw InvalidDestination("Missing branch for \(step.title).") }
        if let name = assignments[step.id] {
          guard let target = cards.firstIndex(where: { $0.alias?.lowercased() == name.lowercased() }) else {
            throw InvalidDestination("No \(platform.displayName) destination named “\(name)”. Set alias on its rewrite too.")
          }
          guard !step.startsPost || owner == target else {
            throw InvalidDestination("Move the steps that follow a rewrite, or edit the rewrite's alias in steps.")
          }
          owner = target
        }
        if step.id == cards[owner].id.rewriteID {
          groups[owner].insert(step, at: 0)
        } else {
          groups[owner].append(step)
        }
      }
      for (order, step) in groups.joined().enumerated() {
        steps[indices[order]] = step
        steps[indices[order]].orderIndex = order
      }
    }
  }

  /// Unnamed sequential rewrites are one destination. Compare only the resulting posts.
  static func validate(_ steps: [WorkflowStepDefinition]) throws {
    for platform in Set(steps.compactMap(\.branchPlatform)) {
      var names = Set<String>()
      let cards = WorkflowGraphBuilder.destinations(for: platform, in: steps).filter(\.composers.isEmpty)
      for post in cards + WorkflowGraphBuilder.posts(for: platform, in: steps) {
        guard names.insert((post.alias ?? platform.displayName).lowercased()).inserted else {
          throw InvalidDestination("Give each repeated \(platform.displayName) destination a distinct alias.")
        }
      }
    }
    _ = try WorkflowGraphValidator.topologicalOrder(steps: steps, edges: WorkflowGraphBuilder.deriveEdges(from: steps))
  }
}

extension [WorkflowStepDefinition] {
  /// The saved step an agent edit refers to, and the ID the edited step must use. Runs find their results and
  /// videos by step ID, so an edited step keeps it. Sending the same ID again copies the settings to a new step.
  func identity(for id: UUID?, kind: StepKind, claimed: inout Set<UUID>) -> (existing: WorkflowStepDefinition?, id: UUID) {
    guard let existing = first(where: { $0.id == id && $0.kind == kind }) else { return (nil, UUID()) }
    return (existing, claimed.insert(existing.id).inserted ? existing.id : UUID())
  }
}
