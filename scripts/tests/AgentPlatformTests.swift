import Foundation
import SwiftData

extension StudioWorkflowTests {
  @MainActor static func verifyAgentPlatforms(in directory: URL) async throws {
    precondition(FineTextSession.current == .empty)
    try verifyAgentBranchRouting()
    try verifyLocalizedPostParts()
    try await verifyAgentEditKeepsVideos(in: directory)
    let preferences = Preferences()
    let platform = CustomPlatform(name: "Bulletin", instruction: "Keep the date", folder: " Work / News ",
                                  tone: .friendly, characterLimit: 300, variants: [.init(name: "Digest")])
    preferences.saveCustomPlatform(platform)
    let library = Preferences().customPlatforms
    let digest = library.first!.choices[1]
    precondition(digest.folder == "Work/News" && digest.characterLimit == 300 && digest.tone == .friendly)
    let first = try FlowPlatform.adding([
      .init(platform: .x, alias: " Short ", instructions: "One line"),
      .init(platform: .x, alias: "Long", presetID: "xLongPost"),
    ], to: [], library: library, languageCode: "ja")
    let steps = try FlowPlatform.adding([
      .init(platform: .custom, alias: "Morning", presetID: digest.presetID),
      .init(platform: .custom, alias: "Evening", presetID: digest.presetID),
    ], to: first, library: library)
    precondition(steps.filter { $0.branchPlatform == .x } == first.filter { $0.branchPlatform == .x })
    let posts = WorkflowGraphBuilder.destinations(for: .x, in: steps)
    precondition(posts.map(\.alias) == ["Short", "Long"])
    precondition(posts.map { $0.steps.map(\.kind) } == [[.rewrite, .translate], [.rewrite, .translate]])
    precondition(posts[0].rewrite?.instructions == "One line" && posts[1].rewrite?.presetID == "xLongPost")
    precondition(Set(steps.map(\.id)).count == steps.count)
    let url = directory.appending(path: "agent-platforms.store")
    let store = StudioPersistence.makeContainer(url: url)
    defer { withExtendedLifetime(store) {} }
    let context = store.container.mainContext
    let flow = Workflow(name: "Morning and evening")
    let version = WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: steps)
    flow.versions.append(version)
    context.insert(flow)
    let draft = ContentDraft(originalText: "Friday launch", enabledPlatforms: [.x, .custom])
    context.insert(draft)
    try context.save()
    preferences.deleteCustomPlatform(platform.id)
    let reopened = StudioPersistence.makeContainer(url: url)
    let saved = try reopened.container.mainContext.fetch(FetchDescriptor<WorkflowVersion>()).first!
    precondition(saved.targetPlatforms == [.x, .custom] && saved.steps == steps)
    let morning = saved.steps.first { $0.alias == "Morning" }!
    var edited = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .custom)
    try FlowPlatform(platform: .custom).configure(&edited, library: [], previous: morning)
    precondition(edited.customChoice == digest && edited.alias == "Morning")
    let engine = WorkflowExecutionEngine(context: context, executor: MockStepExecutor(sourceFileURL: directory))
    precondition(WorkflowGraphBuilder.posts(for: .x, in: saved.steps).isEmpty, "Only Compose Post steps add posts")
    let posted = WorkflowGraphBuilder.addingComposePosts(to: saved.steps)
    try FlowPlatform.validate(posted)
    let run = try engine.createRun(for: draft, workflow: flow, baseSteps: posted)
    let results = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(results.map(\.destinationName) == ["Short", "Long", "Morning", "Evening"])
    precondition(Set(results.compactMap(\.rewriteStepID)).count == 4)
    precondition(results.filter { $0.platform == .custom }.allSatisfy { $0.captionLimit == 300 && $0.isManual })

    let plain = try FlowPlatform.adding([.init(platform: .x)], to: [], library: [])
    let appended = try FlowPlatform.adding([.init(platform: .x, alias: "Second")], to: plain, library: [])
    precondition(WorkflowGraphBuilder.destinations(for: .x, in: appended).map(\.alias) == [nil, "Second"])
    for invalid in [FlowPlatform(platform: .x, alias: " second "), .init(platform: .x),
                    .init(platform: .custom, presetID: digest.presetID)] {
      do {
        _ = try FlowPlatform.adding([invalid], to: appended, library: [])
        preconditionFailure("Invalid destination accepted")
      } catch is FlowPlatform.InvalidDestination {}
    }
    print("PASS: agent flow aliases, per-post translation, saved custom presets and independent compositions")
  }

  /// An agent edit used to give every step a new ID, so finished videos disappeared from the flow.
  @MainActor static func verifyAgentEditKeepsVideos(in directory: URL) async throws {
    @MainActor final class Executor: WorkflowStepExecutor {
      var calls = 0
      func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
        calls += 1
        let movie = GeneratedMediaPayload(kind: .video, title: input.step.title, sourceURL: nil, rawData: Data("movie".utf8),
          fileExtension: "mp4", mimeType: "video/mp4", source: .filmStudio, durationSeconds: 10,
          filmStudioDocumentID: "film", filmStudioAssetID: "remotion:take")
        return StepExecutionOutput(text: input.upstreamText, mediaAssets: [movie], externalFilmID: "film")
      }
      func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput { preconditionFailure("No job") }
    }
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "agent-edit.store"))
    defer { withExtendedLifetime(store) {} }
    let context = store.container.mainContext
    let executor = Executor()
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: directory)
    let steps = [WorkflowStepDefinition(kind: .originalText), WorkflowStepDefinition(kind: .generateVideo, title: "Film", orderIndex: 1)]
    let flow = Workflow(name: "Agent edit")
    let draft = ContentDraft(originalText: "Article", workflowID: flow.id)
    context.insert(flow)
    context.insert(draft)
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: steps))
    flow.currentVersionNumber = 1
    let run = try engine.createRun(for: draft, workflow: flow, baseSteps: steps)
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let videos = run.result(for: steps[1].id)!.outputMediaAssetIDs
    precondition(videos.count == 1 && executor.calls == 1)

    var claimed = Set<UUID>()
    var edited = steps.map { step in
      let match = steps.identity(for: step.id, kind: step.kind, claimed: &claimed)
      precondition(match.existing == step && match.id == step.id)
      return WorkflowStepDefinition(id: match.id, kind: step.kind, title: step.title, orderIndex: step.orderIndex)
    }
    let copy = steps.identity(for: steps[1].id, kind: .generateVideo, claimed: &claimed)
    precondition(copy.existing == steps[1] && copy.id != steps[1].id, "A repeated ID is a new step with the same settings")
    let changed = steps.identity(for: steps[1].id, kind: .rewrite, claimed: &claimed)
    precondition(changed.existing == nil && changed.id != steps[1].id, "A video result cannot belong to a rewrite")
    precondition(steps.identity(for: nil, kind: .generateVideo, claimed: &claimed).existing == nil)

    edited.append(WorkflowStepDefinition(kind: .generateVideo, title: "Second film", orderIndex: 2))
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 2, steps: edited))
    flow.currentVersionNumber = 2
    try engine.extendRun(run, draft: draft, workflow: flow)
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .incomplete)
    precondition(executor.calls == 2 && run.result(for: edited[1].id)?.outputMediaAssetIDs == videos)
    print("PASS: agent flow edits keep step IDs, finished videos and run results")
  }

  static func verifyAgentBranchRouting() throws {
    var steps = try FlowPlatform.adding([
      .init(platform: .youtube, alias: "long"), .init(platform: .youtube, alias: "short"),
      .init(platform: .x, alias: "short")
    ], to: [], library: [])
    let short = steps.first { $0.branchPlatform == .youtube && $0.alias == "short" }!
    let long = steps.first { $0.alias == "long" }!
    let kinds: [StepKind] = [.generateNarrative, .translate, .generateImage, .generateNarration,
                             .generateMusic, .generateVideo, .translateVideo, .compose, .review]
    let media = kinds.enumerated().map { index, kind in
      WorkflowStepDefinition(kind: kind, branchPlatform: .youtube, orderIndex: index + 1,
                             targetLanguageCode: kind.isTranslation ? "ja" : nil)
    }
    // The existing short card has only its Rewrite. All nine steps are on the long card.
    let index = steps.firstIndex { $0.id == short.id }!
    steps[index].orderIndex = media.count + 1
    steps.insert(contentsOf: media, at: index)
    precondition(WorkflowGraphBuilder.branches(for: [.youtube], in: steps).map { $0.steps.count } == [10, 1])
    try FlowPlatform.route(Dictionary(uniqueKeysWithValues: media.map { ($0.id, "short") }), in: &steps)
    try FlowPlatform.validate(steps)
    let saved = WorkflowVersion(workflowID: UUID(), versionNumber: 1, steps: steps)
    let cards = WorkflowGraphBuilder.branches(for: saved.targetPlatforms, in: saved.steps)
    precondition(cards.map(\.title) == ["YouTube · long", "YouTube · short", "X · short"])
    precondition(cards[0].steps.map(\.id) == [long.id])
    precondition(cards[1].steps.map(\.id) == [short.id] + media.map(\.id))
    let aliases = FlowPlatform.aliases(in: saved.steps)
    precondition(cards[1].steps.allSatisfy { aliases[$0.id] == "short" })
    precondition(WorkflowGraphValidator.downstreamStepIDs(from: short.id, edges: saved.edges) == Set(media.map(\.id)))
    precondition(WorkflowGraphValidator.downstreamStepIDs(from: long.id, edges: saved.edges).isEmpty)
    let members = aliases.filter { id, _ in !steps.contains { $0.id == id && $0.startsPost } }
    try FlowPlatform.route(members, in: &steps)
    precondition(steps == saved.steps)
    for id in [media[0].id, UUID(), steps[0].id] {
      do {
        try FlowPlatform.route([id: "missing"], in: &steps)
        preconditionFailure("Accepted unknown alias, stale ID or shared step")
      } catch is FlowPlatform.InvalidDestination {}
    }
    var videoOnly = StarterFlows.multilingualLaunchSteps()
    let youtube = videoOnly.filter { $0.branchPlatform == .youtube }
    try FlowPlatform.route([youtube[0].id: "launch"], in: &videoOnly)
    precondition(youtube.allSatisfy { FlowPlatform.aliases(in: videoOnly)[$0.id] == "launch" })
    print("PASS: nine video and translation steps routed to YouTube · short, distinct siblings and stable readback")
  }

  /// A video and two language-specific title/description/compose groups, then two
  /// independently scripted shorts. Older agents marked only the first English title.
  static func verifyLocalizedPostParts() throws {
    var youtube: [WorkflowStepDefinition] = []
    func add(_ kind: StepKind, _ language: String? = nil, preset: String? = nil, alias: String? = nil) {
      var step = WorkflowStepDefinition(kind: kind, branchPlatform: .youtube, orderIndex: youtube.count,
                                        targetLanguageCode: language, presetID: preset, dependsOnPrevious: kind != .rewrite)
      step.destinationAlias = alias
      youtube.append(step)
    }
    for alias: String? in [nil, "YouTube Shorts", "short"] {
      if let alias {
        add(.rewrite, "zh-Hans", alias: alias)
        add(.factCheck)
      }
      add(.generateVideo, "zh-Hans")
      add(.translateVideo, "en")
      for language in ["zh-Hans", "en"] {
        add(.rewrite, language, preset: "youtubeTitle")
        add(.rewrite, language, preset: "youtubeDescription")
        add(.compose, language)
      }
    }
    youtube[5].isPostPart = true
    var split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.youtube])
    split.setPlatformContent(PostContent(title: youtube[5].id, text: youtube[6].id), for: .youtube)
    let original = [WorkflowStepDefinition(kind: .originalText), split] + youtube
    let version = WorkflowVersion(workflowID: UUID(), versionNumber: 46, steps: original)
    let raw = try JSONEncoder().encode(original)
    version.stepsData = raw
    let lastSix = Dictionary(uniqueKeysWithValues: youtube.suffix(6).map { ($0.id, "short") })
    var steps = original
    try FlowPlatform.route(lastSix, in: &steps)
    try FlowPlatform.validate(steps)
    precondition(steps == version.steps && version.stepsData == raw)
    precondition(steps.map(\.id) == original.map(\.id))
    let cards = WorkflowGraphBuilder.branches(for: [.youtube], in: steps)
    precondition(cards.map(\.alias) == [nil, "YouTube Shorts", "short"])
    precondition(cards.map { $0.steps.count } == [8, 10, 10])
    let aliases = FlowPlatform.aliases(in: steps)
    precondition(youtube.suffix(10).allSatisfy { aliases[$0.id] == "short" })
    precondition(cards[2].steps.filter { $0.isPostPart == true }.count == 4)
    let posted = WorkflowGraphBuilder.addingComposePosts(to: steps)
    try FlowPlatform.validate(posted)
    precondition(WorkflowGraphBuilder.posts(for: .youtube, in: posted).count == cards.count)
    for card in cards {
      let plan = WorkflowGraphBuilder.postPlans(for: card, in: posted)[0]
      precondition(plan.title?.id == card.steps[card.steps.count - 3].id)
      precondition(plan.chosenText?.id == card.steps[card.steps.count - 2].id)
      precondition(plan.steps.filter { $0.kind == .generateVideo }.count == 1)
    }
    let appended = try FlowPlatform.adding([.init(platform: .youtube, alias: "trailer")], to: steps, library: [])
    precondition(WorkflowGraphBuilder.destinations(for: .youtube, in: appended).count == 4)
    let copy = WorkflowVersion(workflowID: version.workflowID, versionNumber: 47, steps: steps)
    precondition(copy.steps == steps)
    var duplicate = steps
    duplicate[10].destinationAlias = "SHORT"
    do {
      try FlowPlatform.validate(duplicate)
      preconditionFailure("Distinct posts must still have distinct aliases")
    } catch is FlowPlatform.InvalidDestination {}
    print("PASS: localized title and description rewrites stay on their video with the correct post sources")
  }
}
