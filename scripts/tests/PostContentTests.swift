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
    let upload = WorkflowStepDefinition(kind: .composePost, branchPlatform: .youtube, orderIndex: 4)
    let update = WorkflowStepDefinition(kind: .composePost, branchPlatform: .x, orderIndex: 2)
    let base = [source, split, summary, cover, title, thumbnail, short, hero, upload, update]

    func branch(_ platform: PublishingPlatform, _ steps: [WorkflowStepDefinition]) -> WorkflowGraphBuilder.Branch {
      WorkflowGraphBuilder.branches(for: [platform], in: steps).last!
    }
    func plan(_ platform: PublishingPlatform, _ steps: [WorkflowStepDefinition]) -> PostPlan {
      WorkflowGraphBuilder.postPlans(for: branch(platform, steps), in: steps).first!
    }
    func choose(_ content: PostContent, _ platform: PublishingPlatform, _ steps: inout [WorkflowStepDefinition]) {
      WorkflowGraphBuilder.setPostContent(content, for: plan(platform, steps), in: &steps)
    }

    // A title never becomes the caption or another post, even on a named card.
    precondition(plan(.youtube, base).text?.id == summary.id && plan(.youtube, base).chosenMedia == nil)
    var steps = base
    choose(PostContent(title: title.id, media: [thumbnail.id]), .youtube, &steps)
    precondition(steps[8].postContent?.title == title.id)
    precondition(plan(.youtube, steps).title?.id == title.id && plan(.x, steps).content.isAutomatic)
    WorkflowGraphBuilder.setAlias("Launch", for: branch(.youtube, steps), in: &steps)
    precondition(WorkflowGraphBuilder.destinations(for: .youtube, in: steps).count == 1)
    precondition(steps.first { $0.id == summary.id }?.destinationAlias == "Launch")
    precondition(plan(.youtube, steps).title?.id == title.id)
    func generated(_ steps: [WorkflowStepDefinition]) -> [String] {
      steps.filter { $0.kind != .composePost }.map(\.configurationFingerprint)
    }
    precondition(generated(steps) == generated(base))

    // Copies point at their own steps. Removed steps fall back to the flow.
    let flow = Workflow(name: "Video")
    let copy = try flow.duplicate(named: "Copy", steps: steps).currentVersion!.steps
    precondition(plan(.youtube, copy).title?.id == copy[4].id && plan(.youtube, copy).chosenMedia?.map(\.id) == [copy[5].id])
    precondition(copy[4].id != title.id)
    precondition(plan(.youtube, steps.filter { $0.id != thumbnail.id }).chosenMedia == nil)
    var none = steps
    choose(PostContent(media: []), .youtube, &none)
    precondition(plan(.youtube, none).chosenMedia?.isEmpty == true && plan(.youtube, none).title == nil)

    // Moving a shared step below the split keeps it as each post's source.
    let translate = WorkflowStepDefinition(kind: .translate, orderIndex: 1, targetLanguageCode: "ja")
    var shared = steps
    shared[1].orderIndex = 2
    shared.append(translate)
    choose(PostContent(text: translate.id), .x, &shared)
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
    choose(PostContent(text: title.id), .youtube, &waiting)
    await executor.setOffline(title.id)
    let blocked = try engine.createRun(for: draft, workflow: nil, baseSteps: waiting)
    let ready = try await engine.execute(run: blocked, originalText: draft.originalText, storageHealth: .persistent)
    precondition(ready.map(\.platform) == [.x])

    for (raw, clean) in [("\"Ship faster\"", "Ship faster"), ("Title: One\n\nTwo", "One"), ("\n**Bold** move", "Bold move"), ("", "")] {
      precondition(PostContent.title(from: raw) == clean, PostContent.title(from: raw))
    }
    print("PASS: posts take their title, text and media from chosen steps across aliases, copies, moves and reruns")
    try await composePosts(in: directory, picture: picture)
  }

  /// One card can make several finished outputs. Each Compose Post step turns its share into a post.
  @MainActor private static func composePosts(in directory: URL, picture: URL) async throws {
    let source = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.x, .linkedin])
    let first = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x)
    let firstImage = WorkflowStepDefinition(kind: .generateImage, branchPlatform: .x, orderIndex: 1)
    let second = WorkflowStepDefinition(kind: .translate, branchPlatform: .x, orderIndex: 2, targetLanguageCode: "ja")
    let secondImage = WorkflowStepDefinition(kind: .generateImage, branchPlatform: .x, orderIndex: 3)
    let other = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .linkedin)
    let base = [source, split, first, firstImage, second, secondImage, other]

    /// The X lane with Compose Post steps after the given steps.
    func adding(_ composers: [(after: UUID, step: WorkflowStepDefinition)]) -> [WorkflowStepDefinition] {
      var lane = [first, firstImage, second, secondImage]
      for composer in composers { lane.insert(composer.step, at: lane.firstIndex { $0.id == composer.after }! + 1) }
      for index in lane.indices { lane[index].orderIndex = index }
      return [source, split] + lane + [other]
    }
    func posts(_ steps: [WorkflowStepDefinition]) -> [PostPlan] {
      WorkflowGraphBuilder.branches(for: [.x], in: steps).flatMap { WorkflowGraphBuilder.postPlans(for: $0, in: steps) }
    }
    let english = WorkflowStepDefinition(kind: .composePost, branchPlatform: .x)
    var japanese = WorkflowStepDefinition(kind: .composePost, branchPlatform: .x)
    let both = adding([(firstImage.id, english), (secondImage.id, japanese)])

    // Only Compose Post steps make posts. Unnamed posts stay distinguishable.
    precondition(posts(base).isEmpty)
    precondition(posts(both).map(\.composer?.id) == [english.id, japanese.id] && posts(both).map(\.name) == ["X 1", "X 2"])
    precondition(posts(both).map { $0.text?.id } == [first.id, second.id])
    precondition(posts(both).map { $0.automaticMedia.map(\.id) } == [[firstImage.id], [secondImage.id]])
    precondition(WorkflowGraphBuilder.posts(for: .linkedin, in: both).isEmpty)
    // A caption-only follow-up reuses the media before it.
    let trailing = adding([(firstImage.id, english), (second.id, japanese)])
    precondition(posts(trailing)[1].text?.id == second.id && posts(trailing)[1].automaticMedia.map(\.id) == [firstImage.id])

    // Other steps keep their inputs, so adding a post never repeats paid work.
    func inputs(_ steps: [WorkflowStepDefinition]) -> [UUID: UUID] {
      Dictionary(uniqueKeysWithValues: WorkflowGraphBuilder.deriveEdges(from: steps)
        .filter { $0.toStepID != english.id && $0.toStepID != japanese.id }.map { ($0.toStepID, $0.fromStepID) })
    }
    precondition(inputs(both) == inputs(base))
    var stray = english
    stray.branchPlatform = nil
    stray.orderIndex = 2
    let invalid = base + [stray]
    do {
      _ = try WorkflowGraphValidator.topologicalOrder(steps: invalid, edges: WorkflowGraphBuilder.deriveEdges(from: invalid))
      preconditionFailure("A shared Compose Post step has no platform")
    } catch WorkflowValidationError.invalidPostStep {}

    // Copies keep choosing their own steps.
    var chosen = both
    WorkflowGraphBuilder.setPostContent(PostContent(text: first.id, media: [secondImage.id, firstImage.id]), for: posts(chosen)[1], in: &chosen)
    let copy = try Workflow(name: "Posts").duplicate(named: "Copy", steps: chosen).currentVersion!.steps
    precondition(posts(copy)[1].chosenText?.id == copy[2].id && posts(copy)[1].chosenMedia?.count == 2 && copy[2].id != first.id)

    let store = StudioPersistence.makeContainer(url: directory.appending(path: "compose-posts.store"))
    let context = store.container.mainContext
    let executor = MockStepExecutor(sourceFileURL: picture)
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: directory.appending(path: "compose-media"))
    let draft = ContentDraft(originalText: "Start", enabledPlatforms: [.x, .linkedin])
    let flow = Workflow(name: "Two posts")
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: base))
    context.insert(draft)
    context.insert(flow)
    draft.selectedWorkflowID = flow.id
    func save(_ steps: [WorkflowStepDefinition]) {
      flow.currentVersionNumber += 1
      flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: flow.currentVersionNumber, steps: steps))
    }
    func stored(_ run: WorkflowRun) throws -> [PlatformComposition] {
      try context.fetch(FetchDescriptor<PlatformComposition>()).filter { $0.runID == run.id && $0.platform == .x }
        .sorted { $0.destinationName < $1.destinationName }
    }
    @discardableResult func execute(_ run: WorkflowRun, scope: WorkflowExecutionScope = .resume) async throws -> [PlatformComposition] {
      try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: scope)
    }

    let run = try engine.createRun(for: draft, workflow: flow, baseSteps: base)
    let unposted = try await execute(run)
    let empty = try stored(run)
    precondition(unposted.isEmpty && empty.isEmpty && run.status == .completed && !run.postsNotice.isEmpty)
    // Older runs made a post for the card itself.
    let older = PlatformComposition(draftID: draft.id, runID: run.id, platform: .x, caption: "Older caption")
    older.mediaAssetIDs = [firstImage, secondImage].map { run.result(for: $0.id)!.outputMediaAssetIDs.last! }
    older.hashtags = ["#kept"]
    context.insert(older)
    let paid = await executor.executedStepIDs.count

    // The first Compose Post step takes over the card's older post. The second adds another.
    save(both)
    try engine.applyLatestSettings(to: run, draft: draft, workflow: flow)
    try await execute(run)
    var made = try stored(run)
    precondition(made.count == 2 && made.map(\.destinationName) == ["X 1", "X 2"])
    precondition(made[0].id == older.id && made[0].hashtags == ["#kept"] && made[0].rewriteStepID == english.id)
    precondition(made.map(\.caption) == ["[X] Start", "[JA] [X] Start"], "\(made.map(\.caption))")
    let images = [firstImage, secondImage].map { run.result(for: $0.id)!.outputMediaAssetIDs.last! }
    precondition(made.map(\.mediaAssetIDs) == [[images[0]], [images[1]]])
    precondition(run.status == .completed && run.postsNotice.isEmpty)
    let unchanged = await executor.executedStepIDs.count
    precondition(unchanged == paid, "Adding posts repeated a finished step")

    // Renaming a post or changing its outputs updates Composer without running anything else.
    japanese.postContent = PostContent(text: first.id, media: [secondImage.id, firstImage.id])
    japanese.setStepAlias("日本語")
    save(adding([(firstImage.id, english), (secondImage.id, japanese)]))
    try engine.applyLatestSettings(to: run, draft: draft, workflow: flow)
    try await execute(run)
    made = try stored(run)
    let renamed = made.first { $0.rewriteStepID == japanese.id }!
    precondition(made.count == 2 && renamed.destinationName == "日本語" && renamed.caption == "[X] Start")
    precondition(renamed.mediaAssetIDs == [images[1], images[0]])
    let after = await executor.executedStepIDs.count
    precondition(after == paid)

    // Rerunning a source step refreshes the posts that use it.
    try await execute(run, scope: .step(secondImage.id))
    let latest = run.result(for: secondImage.id)!.outputMediaAssetIDs.last!
    precondition(latest != images[1] && renamed.mediaAssetIDs == [latest, images[0]] && made.first { $0.id != renamed.id }!.mediaAssetIDs == [images[0]])

    // Removing the steps leaves saved posts alone and adds nothing in their place.
    save(base)
    try engine.applyLatestSettings(to: run, draft: draft, workflow: flow)
    let none = try await execute(run)
    let remaining = try stored(run)
    precondition(none.isEmpty && Set(remaining.map(\.id)) == Set(made.map(\.id)))

    // Naming the card and adding its first Compose Post step in one edit still carries the older post over.
    let renamedRun = try engine.createRun(for: draft, workflow: flow, baseSteps: base)
    try await execute(renamedRun)
    let unnamed = PlatformComposition(draftID: draft.id, runID: renamedRun.id, platform: .x, caption: "Older caption")
    context.insert(unnamed)
    var named = adding([(secondImage.id, english)])
    named[2].destinationAlias = "Launch"
    save(named)
    try engine.applyLatestSettings(to: renamedRun, draft: draft, workflow: flow)
    try await execute(renamedRun)
    let carried = try stored(renamedRun)
    precondition(carried.map(\.id) == [unnamed.id] && unnamed.rewriteStepID == english.id && unnamed.destinationName == "Launch")

    // Flows built without the step editor get one per card, with the choices an older flow saved for it.
    var saved = base
    saved[1].setPlatformContent(PostContent(text: first.id, media: [firstImage.id]), for: .x)
    let account = UUID()
    saved[2].preferredAccountID = account
    let filled = WorkflowGraphBuilder.addingComposePosts(to: saved)
    precondition(filled.filter { $0.kind == .composePost }.map(\.branchPlatform) == [.x, .linkedin])
    precondition(posts(filled).count == 1 && posts(filled)[0].chosenText?.id == first.id && posts(filled)[0].chosenMedia?.map(\.id) == [firstImage.id])
    precondition(posts(filled)[0].destination.preferredAccountID == account && inputs(filled.filter { $0.kind != .composePost }) == inputs(base))
    precondition(WorkflowGraphBuilder.addingComposePosts(to: filled).count == filled.count)
    let bare = WorkflowGraphBuilder.addingComposePosts(to: [source, split])
    let plain = try engine.createRun(for: draft, workflow: nil, baseSteps: bare)
    let plainPosts = try await execute(plain)
    precondition(Set(plainPosts.map(\.platform)) == [.x, .linkedin] && plainPosts.allSatisfy { $0.caption == "Start" })

    // A failed output holds back only the post that uses it.
    await executor.setOffline(second.id)
    let partial = try engine.createRun(for: draft, workflow: nil, baseSteps: both)
    let ready = try await execute(partial)
    precondition(ready.filter { $0.platform == .x }.map(\.rewriteStepID) == [english.id])

    // YouTube titles and localized descriptions belong to the post they were written for.
    func part(_ preset: String, _ order: Int) -> WorkflowStepDefinition {
      var step = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .youtube, orderIndex: order, presetID: preset)
      step.isPostPart = true
      return step
    }
    let videos = [0, 4].map { WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, orderIndex: $0) }
    let titles = [part("youtubeTitle", 1), part("youtubeTitle", 5)]
    let descriptions = [part("youtubeDescription", 2), part("youtubeDescription", 6)]
    let composers = [3, 7].map { WorkflowStepDefinition(kind: .composePost, branchPlatform: .youtube, orderIndex: $0) }
    var channel = [source, split] + videos + titles + descriptions + composers
    for composer in composers {
      let plan = WorkflowGraphBuilder.postPlan(platform: .youtube, postID: composer.id, in: channel)!
      WorkflowGraphBuilder.setPostContent(WorkflowGraphBuilder.suggestedContent(for: plan), for: plan, in: &channel)
    }
    let uploads = WorkflowGraphBuilder.posts(for: .youtube, in: channel).map { WorkflowGraphBuilder.postPlan(for: $0, platform: .youtube, in: channel) }
    precondition(uploads.map { $0.title?.id } == titles.map(\.id) && uploads.map { $0.text?.id } == descriptions.map(\.id))
    precondition(uploads.map { $0.automaticMedia.map(\.id) } == videos.map { [$0.id] })
    print("PASS: only Compose Post steps add posts, split outputs into posts and never repeat paid steps")
    try await recomposeSavedPosts(in: directory, picture: picture)
  }

  @MainActor private static func recomposeSavedPosts(in directory: URL, picture: URL) async throws {
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "reuse.store"))
    let context = store.container.mainContext
    let executor = MockStepExecutor(sourceFileURL: picture)
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: directory)
    let flow = Workflow(name: "Seven posts")
    let draft = ContentDraft(originalText: "Source", enabledPlatforms: [.youtube])
    draft.selectedWorkflowID = flow.id
    context.insert(flow)
    context.insert(draft)
    let source = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.youtube])
    let movie = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube)
    let translated = WorkflowStepDefinition(kind: .translateVideo, branchPlatform: .youtube, orderIndex: 1, targetLanguageCode: "ja")
    let image = WorkflowStepDefinition(kind: .generateImage, branchPlatform: .youtube, orderIndex: 2)
    let base = [source, split, movie, translated, image]
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: base))
    let run = try engine.createRun(for: draft, workflow: flow, baseSteps: base)
    for result in run.stepResults {
      result.outputText = result.stepID == translated.id ? "日本語" : "Source"
      result.state = .completed
    }
    run.status = .completed
    func asset(_ kind: MediaAssetKind, _ path: String) -> MediaAsset {
      let item = MediaAsset(draftID: draft.id, runID: run.id, kind: kind, title: path,
                            relativeFilePath: path, mimeType: "application/octet-stream", source: .filmStudio)
      context.insert(item)
      return item
    }
    let original = asset(.video, "original.mp4")
    let localized = asset(.renderedVideo, "ja.mp4")
    let cover = asset(.image, picture.lastPathComponent)
    try Data([1]).write(to: original.localURL(in: directory))
    run.result(for: movie.id)!.outputMediaAssetIDs = [original.id]
    run.result(for: translated.id)!.outputMediaAssetIDs = [original.id, localized.id]
    run.result(for: image.id)!.outputMediaAssetIDs = [original.id, localized.id, cover.id]
    let steps = (0..<7).map { index in
      var step = WorkflowStepDefinition(kind: .composePost, branchPlatform: .youtube, orderIndex: 3 + index)
      step.postContent = index == 0 ? PostContent(text: translated.id, media: [translated.id])
        : PostContent(text: source.id, media: [image.id, movie.id])
      return step
    }
    let unrelated = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, orderIndex: 10)
    flow.currentVersionNumber = 2
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 2, steps: base + steps + [unrelated]))
    draft.originalText = "Edited after generation"
    do {
      _ = try await engine.recomposePosts(run: run, draft: draft, workflow: flow, stepIDs: [movie.id])
      preconditionFailure("A video is not a Compose Post step")
    } catch WorkflowEngineError.unavailableStep {}
    precondition(run.workflowVersionNumber == 1)
    func reuse(_ ids: Set<UUID>? = nil, update: Bool = false) async throws -> WorkflowExecutionEngine.Recomposition {
      try await engine.recomposePosts(run: run, draft: draft, workflow: flow, stepIDs: ids, updateExisting: update)
    }
    let partial = try await reuse()
    precondition(partial.created.count == 6 && partial.skipped[steps[0].id] != nil)
    precondition(partial.created.allSatisfy { $0.caption == "Source" && $0.mediaAssetIDs == [cover.id, original.id] })
    precondition(run.result(for: steps[0].id)?.state == .waiting)
    let edited = partial.created[0]
    edited.caption = "Keep my edits"
    try Data([2]).write(to: localized.localURL(in: directory))
    let completed = try await reuse([steps[0].id])
    precondition(completed.created.count == 1 && completed.created[0].caption == "日本語")
    precondition(completed.created[0].mediaAssetIDs == [localized.id])
    let again = try await reuse()
    precondition(again.created.isEmpty && again.updated.isEmpty && again.skipped.count == 7 && edited.caption == "Keep my edits")
    edited.isLockedAfterPublish = true
    let refreshed = try await reuse(update: true)
    precondition(refreshed.updated.count == 6 && edited.caption == "Keep my edits" && edited.isLockedAfterPublish)
    let saved = try context.fetch(FetchDescriptor<PlatformComposition>())
    let executed = await executor.executedStepIDs
    precondition(saved.count == 7 && executed.isEmpty && run.result(for: unrelated.id)?.state == .waiting)
    precondition(run.result(for: translated.id)?.outputMediaAssetIDs == [original.id, localized.id])
    precondition(draft.originalText == "Edited after generation" && draft.latestRunID == run.id)
    let motion = asset(.video, "preview.motion")
    func files(_ ids: [UUID], draftID: UUID) throws -> [UUID] {
      try MediaAsset.savedPostFiles(ids, for: draftID, in: [motion, original, localized, cover], directory: directory)
    }
    precondition((try? files([motion.id], draftID: draft.id)) == nil)
    precondition((try? files([original.id], draftID: UUID())) == nil)
    precondition((try? files([cover.id, UUID()], draftID: draft.id)) == nil)
    localized.filmStudioAssetID = "live:" + motion.id.uuidString
    let resolved = try files([motion.id, cover.id], draftID: draft.id)
    precondition(resolved == [localized.id, cover.id])

    // A post from before Compose Post steps has already been edited in Composer. Installing the
    // first Compose Post must not create an eighth post or overwrite those edits.
    let secondFlow = Workflow(name: "Automatic post")
    let old = [source, split, movie]
    secondFlow.versions.append(WorkflowVersion(workflowID: secondFlow.id, versionNumber: 1, steps: old))
    context.insert(secondFlow)
    let other = try engine.createRun(for: draft, workflow: secondFlow, baseSteps: old)
    for result in other.stepResults {
      result.outputText = "Original caption"
      result.state = .completed
    }
    let video = asset(.video, "original.mp4")
    video.runID = other.id
    other.result(for: movie.id)!.outputMediaAssetIDs = [video.id]
    let automatic = PlatformComposition(draftID: draft.id, runID: other.id, platform: .youtube, caption: "Manual caption")
    context.insert(automatic)
    var post = WorkflowStepDefinition(kind: .composePost, branchPlatform: .youtube, orderIndex: 1)
    post.postContent = PostContent(text: source.id, media: [movie.id])
    secondFlow.versions.append(WorkflowVersion(workflowID: secondFlow.id, versionNumber: 2, steps: old + [post]))
    secondFlow.currentVersionNumber = 2
    let kept = try await engine.recomposePosts(run: other, draft: draft, workflow: secondFlow)
    precondition(kept.skipped[post.id] != nil && automatic.caption == "Manual caption")
    let changed = try await engine.recomposePosts(run: other, draft: draft, workflow: secondFlow, updateExisting: true)
    precondition(changed.created.isEmpty && changed.updated.map(\.id) == [automatic.id])
    precondition(automatic.mediaAssetIDs == [video.id] && automatic.caption == "Original caption" && other.status == .completed)
    let finalCalls = await executor.executedStepIDs
    precondition(finalCalls.isEmpty)
    print("PASS: seven saved-output posts, missing file recovery, ordered attachments, locked edits and zero generation")
  }
}
