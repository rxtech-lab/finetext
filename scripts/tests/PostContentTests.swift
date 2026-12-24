import Foundation
import SwiftData

enum PostContentTests {
  @MainActor static func run(in directory: URL) async throws {
    let picture = directory.appending(path: "post-content.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: picture)
    let source = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.youtube, .x])
    let summary = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .youtube)
    let cover = WorkflowStepDefinition(kind: .generateImage, branchPlatform: .youtube, orderIndex: 1)
    let title = {
      var step = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .youtube, orderIndex: 2, presetID: "youtubeTitle")
      step.isPostPart = true
      return step
    }()
    let thumbnail = WorkflowStepDefinition(kind: .generateImage, branchPlatform: .youtube, orderIndex: 3)
    let short = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x)
    let hero = WorkflowStepDefinition(kind: .generateImage, branchPlatform: .x, orderIndex: 1)
    let base = [source, split, summary, cover, title, thumbnail, short, hero]

    func branch(_ platform: PublishingPlatform, _ steps: [WorkflowStepDefinition]) -> WorkflowGraphBuilder.Branch {
      WorkflowGraphBuilder.branches(for: [platform], in: steps).last!
    }
    func plan(_ platform: PublishingPlatform, _ steps: [WorkflowStepDefinition]) -> PostPlan {
      WorkflowGraphBuilder.postPlan(for: branch(platform, steps), in: steps)!
    }

    // A title never becomes the caption or another post, even on a named card.
    precondition(plan(.youtube, base).text?.id == summary.id && plan(.youtube, base).chosenMedia == nil)
    var steps = base
    WorkflowGraphBuilder.setPostContent(PostContent(title: title.id, media: [thumbnail.id]), for: branch(.youtube, steps), in: &steps)
    precondition(steps[1].platformContent?["youtube"]?.title == title.id)
    precondition(plan(.youtube, steps).title?.id == title.id && plan(.x, steps).content.isAutomatic)
    WorkflowGraphBuilder.setAlias("Launch", for: branch(.youtube, steps), in: &steps)
    precondition(WorkflowGraphBuilder.destinations(for: .youtube, in: steps).count == 1)
    precondition(steps.first { $0.id == summary.id }?.destinationAlias == "Launch")
    precondition(plan(.youtube, steps).title?.id == title.id)
    precondition(steps.map(\.configurationFingerprint) == base.map(\.configurationFingerprint))

    // Copies point at their own steps. Removed steps fall back to the flow.
    let flow = Workflow(name: "Video")
    let copy = try flow.duplicate(named: "Copy", steps: steps).currentVersion!.steps
    precondition(plan(.youtube, copy).title?.id == copy[4].id && plan(.youtube, copy).chosenMedia?.map(\.id) == [copy[5].id])
    precondition(copy[4].id != title.id)
    precondition(plan(.youtube, steps.filter { $0.id != thumbnail.id }).chosenMedia == nil)
    var none = steps
    WorkflowGraphBuilder.setPostContent(PostContent(media: []), for: branch(.youtube, none), in: &none)
    precondition(plan(.youtube, none).chosenMedia?.isEmpty == true && plan(.youtube, none).title == nil)

    // Moving a shared step below the split keeps it as each post's source.
    let translate = WorkflowStepDefinition(kind: .translate, orderIndex: 1, targetLanguageCode: "ja")
    var shared = steps
    shared[1].orderIndex = 2
    shared.append(translate)
    WorkflowGraphBuilder.setPostContent(PostContent(text: translate.id), for: branch(.x, shared), in: &shared)
    let moved = WorkflowGraphValidator.applyMoveBelowSplit(stepID: translate.id, in: shared, selectedPlatforms: [.x]).updatedSteps
    let source_ = plan(.x, moved).chosenText
    precondition(source_?.kind == .translate && source_?.branchPlatform == .x && source_?.id != translate.id)

    // Each field gets the output of its step.
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "post-content.store"))
    let context = store.container.mainContext
    let executor = MockStepExecutor(sourceFileURL: picture)
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: directory.appending(path: "post-media"))
    let draft = ContentDraft(originalText: "Start", enabledPlatforms: [.youtube, .x])
    context.insert(draft)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: steps)
    let posts = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let video = posts.first { $0.platform == .youtube }!
    let outputs = RunOutputs(run)
    precondition(video.title == "[YouTube] [YouTube] Start" && video.caption == "[YouTube] Start" && video.descriptionText.isEmpty)
    let made = run.result(for: thumbnail.id)!.outputMediaAssetIDs
    precondition(made.count == 2 && video.mediaAssetIDs == [made.last!])
    let kinds = Dictionary(uniqueKeysWithValues: made.map { ($0, MediaAssetKind.image) })
    precondition(outputs.media(madeBy: thumbnail.id, kinds: kinds) == [made.last!])
    precondition(outputs.media(madeBy: title.id, kinds: kinds).isEmpty)
    // Images repeat the text they were given.
    precondition(outputs.author(of: thumbnail.id) == title.id && outputs.author(of: cover.id) == summary.id)
    precondition(outputs.writers(in: plan(.youtube, run.frozenSteps).steps).map(\.id) == [source.id, summary.id, title.id])
    let post = posts.first { $0.platform == .x }!
    precondition(post.title.isEmpty && post.caption == "[X] Start" && post.mediaAssetIDs.count == 1)

    // Regenerating the chosen step replaces its media. A Composer pick outlasts the rerun.
    video.captionStepID = source.id
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .step(thumbnail.id))
    let latest = run.result(for: thumbnail.id)!.outputMediaAssetIDs.last!
    precondition(latest != made.last && video.mediaAssetIDs == [latest] && video.caption == "Start")

    // Don't publish other text while the chosen step is unfinished.
    var waiting = base
    WorkflowGraphBuilder.setPostContent(PostContent(text: title.id), for: branch(.youtube, waiting), in: &waiting)
    await executor.setOffline(title.id)
    let blocked = try engine.createRun(for: draft, workflow: nil, baseSteps: waiting)
    let ready = try await engine.execute(run: blocked, originalText: draft.originalText, storageHealth: .persistent)
    precondition(ready.map(\.platform) == [.x])

    for (raw, clean) in [("\"Ship faster\"", "Ship faster"), ("Title: One\n\nTwo", "One"), ("\n**Bold** move", "Bold move"), ("", "")] {
      precondition(PostContent.title(from: raw) == clean, PostContent.title(from: raw))
    }
    print("PASS: posts take their title, text and media from chosen steps across aliases, copies, moves and reruns")
  }
}
