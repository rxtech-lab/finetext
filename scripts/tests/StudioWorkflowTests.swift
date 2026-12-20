import Foundation
import SwiftData

// Minimal stubs for unrelated app globals referenced in compiled production files.
enum HumanizationEngine: String { case translateGemma }
enum AIDetectorEngine: String { case disabled }
struct TranslationModel { var id = "test"; static let `default` = TranslationModel() }
enum Keychain {
  static func set(_ value: String, account: String) {}
  static func get(account: String) -> String { "" }
  static func delete(account: String) {}
}
enum Prompts {
  static func clean(_ text: String) -> String { text.trimmed }
}

// MARK: - Test Doubles

actor MockFilmStudioTransport: FilmStudioTransport {
  var installed = true
  var generateCalls = 0
  var statusCalls = 0
  var resumeCalls = 0
  var simulateCloudTimeoutOnce = false
  var activeLocalRenders = 0
  var maxConcurrentLocalRenders = 0
  let tempDir: URL

  init(tempDir: URL) { self.tempDir = tempDir }

  nonisolated func isInstalled() -> Bool { true }
  func launchIfNeeded() async throws {}
  func listTools() async throws -> Set<String> {
    ["film_list", "footage_list", "image_generate", "video_generate", "video_job_status", "video_resume", "narration_generate", "music_generate", "sequence_create", "sequence_add_clip", "sequence_render"]
  }

  func callTool(name: String, arguments: [String: String]) async throws -> [String: String] {
    switch name {
    case "video_generate":
      generateCalls += 1
      if arguments["location"] == "local" {
        activeLocalRenders += 1
        maxConcurrentLocalRenders = max(maxConcurrentLocalRenders, activeLocalRenders)
        try? await Task.sleep(for: .milliseconds(60))
        activeLocalRenders -= 1
        let file = tempDir.appending(path: "local_\(generateCalls).mp4")
        try Data("fake-mp4".utf8).write(to: file)
        return ["film_id": arguments["film_id"] ?? "f1", "item_id": "item_\(generateCalls)", "status": "completed", "path": file.path, "duration": "10"]
      }
      if simulateCloudTimeoutOnce {
        simulateCloudTimeoutOnce = false
        throw FilmStudioError.cloudTimeout(filmID: "film_cloud_1", itemID: "vid_1", jobID: "job_cloud_99")
      }
      let file = tempDir.appending(path: "cloud_\(generateCalls).mp4")
      try Data("fake-cloud-mp4".utf8).write(to: file)
      return ["film_id": "film_cloud_1", "item_id": "vid_1", "job_id": "job_cloud_99", "status": "completed", "path": file.path]

    case "video_job_status":
      statusCalls += 1
      return ["film_id": arguments["film_id"] ?? "", "item_id": arguments["item_id"] ?? "", "job_id": arguments["job_id"] ?? "", "status": "interruptedResumable"]

    case "video_resume":
      resumeCalls += 1
      let file = tempDir.appending(path: "resumed_\(resumeCalls).mp4")
      try Data("resumed-mp4-bytes".utf8).write(to: file)
      return ["film_id": arguments["film_id"] ?? "", "item_id": arguments["item_id"] ?? "", "job_id": arguments["job_id"] ?? "", "status": "completed", "path": file.path, "duration": "10"]

    default:
      return ["status": "completed"]
    }
  }
}

actor MockStepExecutor: WorkflowStepExecutor {
  var executedStepIDs: [UUID] = []
  var failOnceStepID: UUID?
  var interruptCloudJobStepID: UUID?
  let sourceFileURL: URL

  init(sourceFileURL: URL) { self.sourceFileURL = sourceFileURL }

  func setFailOnce(_ id: UUID?) { failOnceStepID = id }
  func setInterruptCloud(_ id: UUID?) { interruptCloudJobStepID = id }

  func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
    executedStepIDs.append(input.step.id)
    if failOnceStepID == input.step.id {
      failOnceStepID = nil
      throw FilmStudioError.localRenderInterrupted(filmID: "f_local", itemID: "i_local", reason: "app quit")
    }
    if interruptCloudJobStepID == input.step.id {
      interruptCloudJobStepID = nil
      throw FilmStudioError.cloudTimeout(filmID: "f_cloud", itemID: "i_cloud", jobID: "job_42")
    }
    switch input.step.kind {
    case .factCheck:
      let refs = await ResearchService.factCheck(text: input.upstreamText)
      return StepExecutionOutput(state: .completed, text: input.upstreamText, references: refs)
    case .translate:
      let lang = input.step.targetLanguageCode ?? "ja"
      return StepExecutionOutput(state: .completed, text: "[\(lang.uppercased())] \(input.upstreamText)", costUSD: 0.002)
    case .rewrite:
      let branch = input.step.branchPlatform?.displayName ?? "Shared"
      return StepExecutionOutput(state: .completed, text: "[\(branch)] \(input.upstreamText)", costUSD: 0.001)
    case .generateImage:
      return StepExecutionOutput(
        state: .completed,
        text: input.upstreamText,
        mediaAssets: [
          GeneratedMediaPayload(
            kind: .image, title: "Hero.png", sourceURL: sourceFileURL, rawData: nil,
            fileExtension: "png", mimeType: "image/png", source: .filmStudio,
            durationSeconds: nil, filmStudioDocumentID: "film_1", filmStudioAssetID: "asset_1"
          )
        ]
      )
    default:
      return StepExecutionOutput(state: .completed, text: input.upstreamText)
    }
  }

  func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
    executedStepIDs.append(input.step.id)
    return StepExecutionOutput(state: .completed, text: input.upstreamText, externalFilmID: input.existingFilmID, externalItemID: input.existingItemID, externalJobID: input.existingJobID)
  }
}

struct FailingNetworkConnector: PublishingConnector {
  let platform: PublishingPlatform
  let mode: Mode
  enum Mode: Sendable { case networkDropAmbiguous, confirmedRejection, authExpired }

  var capabilities: ConnectorCapabilities {
    XPublishingConnector().capabilities
  }

  func validate(composition: PlatformCompositionSnapshot, mediaAssets: [MediaAssetSnapshot], account: PublishingAccountSnapshot?) -> [CompositionValidationIssue] { [] }

  func publish(composition: PlatformCompositionSnapshot, mediaAssets: [MediaAssetSnapshot], account: PublishingAccountSnapshot, idempotencyKey: String) async throws -> PublishOutcome {
    switch mode {
    case .networkDropAmbiguous:
      throw URLError(.networkConnectionLost)
    case .confirmedRejection:
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "Validation rejected by server")
    case .authExpired:
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "Token expired during upload")
    }
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Still unconfirmed")
  }

  func fetchAnalytics(remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: nil)
  }
}

// MARK: - Main Test Runner

@main struct StudioWorkflowTests {
  @MainActor static func main() async throws {
    let tempDir = URL(fileURLWithPath: CommandLine.arguments[1])
    let mediaDir = tempDir.appending(path: "ManagedMedia", directoryHint: .isDirectory)

    // 1. V1 -> V2 Migration Test using real on-disk legacy store
    let storeURL = tempDir.appending(path: "migration.store")
    do {
      let v1Schema = Schema([RefinementSession.self, RewriteItem.self, TranslationItem.self, ImageItem.self, GenerationCharge.self])
      let v1Container = try ModelContainer(for: v1Schema, configurations: ModelConfiguration(schema: v1Schema, url: storeURL))
      let ctx = v1Container.mainContext
      let legacySession = RefinementSession()
      legacySession.originalText = "Legacy announcement text"
      legacySession.summaryTitle = "Legacy Launch"
      let rw = RewriteItem(presetID: "x", tone: .casual, model: ModelRef(providerID: UUID(), modelID: "gpt-4o"))
      rw.output = "Legacy X output"
      legacySession.rewrites.append(rw)
      let tr = TranslationItem(language: .japanese, model: ModelRef(providerID: UUID(), modelID: "gpt-4o"), sourceRewriteID: nil)
      tr.output = "レガシー翻訳"
      legacySession.translations.append(tr)
      let charge = GenerationCharge(sessionID: legacySession.id, itemID: rw.id, modelID: "gpt-4o", kind: "rewrite")
      charge.costUSD = 0.042
      ctx.insert(legacySession)
      ctx.insert(charge)
      try ctx.save()
    }

    let migrated = StudioPersistence.makeContainer(url: storeURL)
    precondition(migrated.health.isPersistent, "Expected persistent health after V1->V2 migration")
    let context = migrated.container.mainContext
    let survivingSessions = try context.fetch(FetchDescriptor<RefinementSession>())
    let survivingCharges = try context.fetch(FetchDescriptor<GenerationCharge>())
    precondition(survivingSessions.count == 1 && survivingSessions[0].originalText == "Legacy announcement text")
    precondition(survivingSessions[0].rewrites.first?.output == "Legacy X output")
    precondition(survivingSessions[0].translations.first?.output == "レガシー翻訳")
    precondition(survivingCharges.count == 1 && abs((survivingCharges[0].costUSD ?? 0) - 0.042) < 0.0001)
    let migratedDraftCount = try context.fetchCount(FetchDescriptor<ContentDraft>())
    precondition(migratedDraftCount == 0, "Menu bar history must not become studio drafts during migration")

    // 2. Simulated storage failure -> Temporary session blocks external operations while allowing export
    let tempSession = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    precondition(!tempSession.health.isPersistent)
    let tempDraft = ContentDraft(title: "Offline Memo", originalText: "Important draft content.")
    precondition(tempDraft.exportMarkdown().contains("Important draft content."))

    // 3. DAG Circular Connection Detection
    let s1 = WorkflowStepDefinition(kind: .originalText, title: "Original", orderIndex: 0)
    let s2 = WorkflowStepDefinition(kind: .rewrite, title: "Rewrite", orderIndex: 1)
    let cyclicEdges = [
      WorkflowEdge(fromStepID: s1.id, toStepID: s2.id),
      WorkflowEdge(fromStepID: s2.id, toStepID: s1.id),
    ]
    var caughtCycle = false
    do {
      _ = try WorkflowGraphValidator.topologicalOrder(steps: [s1, s2], edges: cyclicEdges)
    } catch WorkflowValidationError.circularConnection {
      caughtCycle = true
    }
    precondition(caughtCycle, "Circular workflow connection must be rejected")

    // 4. Move Shared Translation Below Split (preview delta + affected branches) & Consolidation Check
    let mlSteps = StarterFlows.multilingualLaunchSteps()
    let translateStep = mlSteps.first(where: { $0.kind == .translate && $0.branchPlatform == nil })!
    let preview = WorkflowGraphValidator.previewMoveBelowSplit(stepID: translateStep.id, in: mlSteps, selectedPlatforms: [.x, .linkedin])!
    precondition(preview.beforeRequestCount == 1 && preview.afterRequestCount == 2)
    precondition(preview.affectedBranches.count == 3, "All 3 branches must be marked affected when shared translation moves")
    let moved = WorkflowGraphValidator.applyMoveBelowSplit(stepID: translateStep.id, in: mlSteps, selectedPlatforms: [.x, .linkedin])
    precondition(WorkflowGraphValidator.translationTiming(for: .x, in: moved.updatedSteps) == .translateFirst)
    precondition(WorkflowGraphValidator.translationTiming(for: .youtube, in: moved.updatedSteps) == .none)
    let consolidation = WorkflowGraphValidator.checkConsolidationAboveSplit(kind: .translate, in: moved.updatedSteps)
    precondition(!consolidation.canConsolidate && !consolidation.differences.isEmpty, "Missing YouTube translate must block consolidation with explanation")

    // 5. Temporary branch leaves saved flow unchanged + resume without repeating completed steps + isolated branch invalidation
    StarterFlows.seedIfNeeded(in: context)
    let workflows = try context.fetch(FetchDescriptor<Workflow>())
    let mlWorkflow = workflows.first(where: { $0.name == "Multilingual Launch" })!
    let savedPlatformsBefore = mlWorkflow.targetPlatforms

    let draft = ContentDraft(
      title: "Launch Post",
      originalText: "FineText supports multiple languages. It reduces writing time by 80%.",
      workflowID: mlWorkflow.id,
      enabledPlatforms: [.x, .linkedin]
    )
    draft.temporaryBranches = [TemporaryBranchOverride(platform: .threads, languageCode: "es", customInstructions: "Casual thread")]
    draft.enabledPlatforms = [.x, .linkedin, .threads]
    context.insert(draft)
    try context.save()

    // Both collections share a store, but browsing history must only show menu sessions.
    let drafts = try context.fetch(FetchDescriptor<ContentDraft>())
    let history = try context.fetch(HistoryStore.descriptor(query: "", limit: HistoryStore.pageSize))
    let draftMatches = try HistoryStore.page(in: context, query: draft.originalText, offset: 0)
    precondition(drafts.map(\.id) == [draft.id])
    precondition(history.map(\.id) == [survivingSessions[0].id] && draftMatches.isEmpty)

    let sourceImageFile = tempDir.appending(path: "filmstudio_hero.png")
    try Data("PNG-BYTES".utf8).write(to: sourceImageFile)
    let mockExecutor = MockStepExecutor(sourceFileURL: sourceImageFile)
    let engine = WorkflowExecutionEngine(context: context, executor: mockExecutor, mediaDirectory: mediaDir)

    // Verify temporary storage blocks external steps
    let blockedRun = try engine.createRun(for: draft, workflow: mlWorkflow, baseSteps: mlWorkflow.currentVersion!.steps)
    _ = try await engine.execute(run: blockedRun, originalText: draft.originalText, storageHealth: tempSession.health)
    precondition(blockedRun.status == .failed, "Temporary storage must block external steps")

    // Normal persistent run with temporary branch
    let run = try engine.createRun(for: draft, workflow: mlWorkflow, baseSteps: mlWorkflow.currentVersion!.steps)
    precondition(mlWorkflow.targetPlatforms == savedPlatformsBefore, "Saved workflow must remain unchanged after adding temporary draft branch")

    // Force one branch step to fail once so we can test resume without repeating completed steps
    let linkedinRewrite = run.frozenSteps.first(where: { $0.branchPlatform == .linkedin && $0.kind == .rewrite })!
    await mockExecutor.setFailOnce(linkedinRewrite.id)
    let comps1 = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(run.result(for: linkedinRewrite.id)?.state == .interrupted)
    let executedBeforeResume = await mockExecutor.executedStepIDs.count

    // Verify no auto-publishing happened
    let postsAfterFlow = try context.fetch(FetchDescriptor<PublishedPost>())
    precondition(postsAfterFlow.isEmpty, "Running a flow must never publish automatically")

    // Verify unresolved fact-check warnings carried into compositions ("80%" flagged as needsReview)
    precondition(comps1.allSatisfy { $0.unresolvedClaimCount >= 1 }, "Unresolved claim warnings must propagate into compositions")

    // Verify newly introduced numeric claim detection in rewrites
    let rewriteDrift = ResearchService.detectNewClaimsInRewrite(
      originalText: "FineText helps teams publish faster.",
      rewrittenText: "FineText helps teams publish 95% faster in 2027."
    )
    precondition(!rewriteDrift.isEmpty && rewriteDrift[0].introducedByRewrite)

    // Verify deleting original Film Studio source file leaves FineText's managed copy intact
    let importedAssets = try context.fetch(FetchDescriptor<MediaAsset>())
    precondition(!importedAssets.isEmpty)
    try FileManager.default.removeItem(at: sourceImageFile)
    precondition(importedAssets[0].fileExists(in: mediaDir), "Deleting original Film Studio asset must leave FineText's local copy usable")

    // Resume interrupted run: completed steps (like X rewrite & shared translate) must NOT re-execute!
    _ = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let executedAfterResume = await mockExecutor.executedStepIDs.count
    precondition(executedAfterResume - executedBeforeResume == 1, "Resume must only execute the interrupted LinkedIn step, not repeat completed steps")
    precondition(run.result(for: linkedinRewrite.id)?.state == .completed)

    // Verify editing one branch leaves unrelated completed branches unchanged
    let xRewrite = run.frozenSteps.first(where: { $0.branchPlatform == .x && $0.kind == .rewrite })!
    engine.markDownstreamOutdated(in: run, afterChangedStepID: xRewrite.id)
    precondition(run.result(for: linkedinRewrite.id)?.state == .completed, "Editing X branch must leave LinkedIn branch completed")

    // 6. Film Studio cloud resume (no duplicate generate) + sequential local renders
    let fsTransport = MockFilmStudioTransport(tempDir: tempDir)
    let fsClient = FilmStudioClient(transport: fsTransport, renderQueue: LocalVideoRenderQueue())
    do {
      // Trigger cloud timeout once, then checkAndResumeVideoJob
      var timedOutJob: (String, String, String)?
      do {
        await fsTransport.setCloudTimeout()
        _ = try await fsClient.generateVideo(filmID: "film_cloud_1", prompt: "Demo", durationSeconds: 10, aspectRatio: "16:9", location: .cloud)
      } catch FilmStudioError.cloudTimeout(let f, let i, let j) {
        timedOutJob = (f, i, j)
      }
      precondition(timedOutJob != nil)
      let resumed = try await fsClient.checkAndResumeVideoJob(filmID: timedOutJob!.0, itemID: timedOutJob!.1, jobID: timedOutJob!.2)
      precondition(resumed.status == .completed && resumed.localFileURL != nil)
      let genCount = await fsTransport.generateCalls
      let statusCount = await fsTransport.statusCalls
      let resumeCount = await fsTransport.resumeCalls
      precondition(genCount == 1 && statusCount == 1 && resumeCount == 1, "Cloud timeout must check status and resume without issuing a second video_generate")

      // Two concurrent local video renders must execute strictly sequentially (maxConcurrent == 1)
      async let v1 = fsClient.generateVideo(filmID: "f1", prompt: "Clip A", durationSeconds: 5, aspectRatio: "16:9", location: .local)
      async let v2 = fsClient.generateVideo(filmID: "f1", prompt: "Clip B", durationSeconds: 5, aspectRatio: "9:16", location: .local)
      _ = try await (v1, v2)
      let maxConcurrent = await fsTransport.maxConcurrentLocalRenders
      precondition(maxConcurrent == 1, "Two local video renders must queue sequentially")
    }

    // 7. All 7 Publishing Connectors + YouTube image-only blocker + Publishing Reliability (success/rejection/ambiguous/auth-expiry)
    let pubService = PublishingService(context: context, registry: .live, mediaDirectory: mediaDir)
    precondition(PublishingPlatform.allCases.count == 7)
    for platform in PublishingPlatform.allCases {
      let connector = pubService.registry.connector(for: platform)
      precondition(connector.platform == platform)
    }

    // YouTube image-only blocker check
    let ytComp = PlatformComposition(draftID: draft.id, platform: .youtube, title: "Launch Video", caption: "Desc")
    ytComp.mediaAssetIDs = [importedAssets[0].id]
    let ytAccount = PublishingAccount(platform: .youtube, handle: "FineText TV", displayName: "FineText TV")
    let ytIssues = pubService.validate(composition: ytComp, mediaAssets: [importedAssets[0]], account: ytAccount)
    precondition(ytIssues.contains(where: { $0.severity == .blocker && $0.code == "video_required" }), "Image-only YouTube composition must show format blocker")

    // Ambiguous network drop disables automatic resubmission
    let xComp = comps1.first(where: { $0.platform == .x })!
    let xAccount = PublishingAccount(platform: .x, handle: "@finetext", displayName: "FineText")
    precondition(!xAccount.autoRefreshEnabled && xAccount.refreshPolicy == .manual, "Metered X account must default to manual refresh")
    context.insert(xAccount)
    let dropService = PublishingService(
      context: context,
      registry: PublishingConnectorRegistry(connectors: [.x: FailingNetworkConnector(platform: .x, mode: .networkDropAmbiguous)]),
      mediaDirectory: mediaDir
    )
    let (ambiguousAttempt, nilPost) = try await dropService.publish(
      composition: xComp, mediaAssets: [], account: xAccount, workflowName: "ML", workflowVersionNumber: 2, storageHealth: .persistent
    )
    precondition(ambiguousAttempt.state == .needsVerification && nilPost == nil)
    var blockedDuplicate = false
    do {
      _ = try await dropService.publish(composition: xComp, mediaAssets: [], account: xAccount, workflowName: "ML", workflowVersionNumber: 2, storageHealth: .persistent)
    } catch PublishingError.ambiguousAttemptRequiresVerification {
      blockedDuplicate = true
    }
    precondition(blockedDuplicate, "Ambiguous acceptance must block automatic resubmission")

    // Confirmed rejection allows retry
    let liComp = comps1.first(where: { $0.platform == .linkedin })!
    let liAccount = PublishingAccount(platform: .linkedin, handle: "Alex", displayName: "Alex", analyticsPermission: .noAccess)
    context.insert(liAccount)
    let rejectService = PublishingService(
      context: context,
      registry: PublishingConnectorRegistry(connectors: [.linkedin: FailingNetworkConnector(platform: .linkedin, mode: .confirmedRejection)]),
      mediaDirectory: mediaDir
    )
    let (rejectedAttempt, _) = try await rejectService.publish(
      composition: liComp, mediaAssets: [], account: liAccount, workflowName: "ML", workflowVersionNumber: 2, storageHealth: .persistent
    )
    precondition(rejectedAttempt.state == .rejected && rejectedAttempt.state.allowsAutomaticRetry)

    // Authorization expiry preserves composition and blocks retry until reauthorized
    let thComp = comps1.first(where: { $0.platform == .threads })!
    let thAccount = PublishingAccount(platform: .threads, handle: "@finetext", displayName: "FineText")
    context.insert(thAccount)
    let expiryService = PublishingService(
      context: context,
      registry: PublishingConnectorRegistry(connectors: [.threads: FailingNetworkConnector(platform: .threads, mode: .authExpired)]),
      mediaDirectory: mediaDir
    )
    let (expiredAttempt, _) = try await expiryService.publish(
      composition: thComp, mediaAssets: [], account: thAccount, workflowName: "ML", workflowVersionNumber: 2, storageHealth: .persistent
    )
    precondition(expiredAttempt.state == .authorizationExpired && thAccount.publishingPermission == .expired)
    precondition(!thComp.caption.isEmpty, "Auth expiry must preserve approved composition")

    // Manual export does NOT create a PublishedPost
    let exportDir = try pubService.exportForManualPublication(composition: thComp, mediaAssets: [], destinationFolder: tempDir)
    precondition(FileManager.default.fileExists(atPath: exportDir.appending(path: "post.txt").path))
    let postsAfterExport = try context.fetch(FetchDescriptor<PublishedPost>())
    precondition(postsAfterExport.isEmpty)

    // 8. Performance Tracking (budget enforcement + timestamped local snapshots) & Agent Insights (exclusions, cloud notice, flow v3 creation)
    let analyticsContainer = StudioPersistence.makeContainer(url: tempDir.appending(path: "analytics.store")).container
    let analyticsCtx = analyticsContainer.mainContext
    StarterFlows.seedIfNeeded(in: analyticsCtx)
    PerformanceTrackingService.seedDemoDataIfNeeded(in: analyticsCtx)
    let analyticsWorkflows = try analyticsCtx.fetch(FetchDescriptor<Workflow>())
    let analyticsML = analyticsWorkflows.first(where: { $0.name == "Multilingual Launch" })!
    let allPosts = try analyticsCtx.fetch(FetchDescriptor<PublishedPost>())
    let allAccounts = try analyticsCtx.fetch(FetchDescriptor<PublishingAccount>())
    let perfService = PerformanceTrackingService(context: analyticsCtx)
    let firstXPost = allPosts.first(where: { $0.platform == .x })!
    let firstXAcct = allAccounts.first(where: { $0.platform == .x && $0.analyticsPermission == .active })!
    let beforeSnapCount = firstXPost.snapshots.count
    _ = await perfService.refresh(post: firstXPost, account: firstXAcct, manual: true)
    precondition(firstXPost.snapshots.count == beforeSnapCount + 1, "Refresh must append a new timestamped snapshot")
    precondition(firstXPost.latestSnapshot?.formattedValue(for: .saves) == "—", "Unavailable metric must format as em-dash")
    precondition(firstXPost.latestSnapshot?.formattedValue(for: .quotes) == "0", "Measured zero must format as 0")

    // Budget limit stops automatic refresh
    firstXAcct.monthlyRequestBudget = firstXAcct.monthlyRequestsUsed
    precondition(!firstXAcct.canAutoRefreshAnalytics, "Exhausted metered budget must stop automatic refreshes")

    // Insights report & cloud sharing notice & flow revision preserving v2
    let insightsService = InsightsAgentService(context: analyticsCtx)
    let manifest = insightsService.buildCloudSharingManifest(question: "Do shorter openings get more replies on X?", posts: allPosts, platformFilter: .x, daysWindow: 30, modelName: "Cloud")
    precondition(manifest.selectedPostCount > 0 && manifest.excludedSummary.contains("credentials"))

    let report = await insightsService.analyze(
      question: "Do shorter openings get more replies on X?",
      posts: allPosts,
      workflows: analyticsWorkflows,
      platformFilter: .x,
      daysWindow: 30,
      modelMode: .local
    )
    precondition(report.comparablePostCount == 12, "Expected 12 comparable X posts, got \(report.comparablePostCount)")
    precondition(report.excludedPostCount == 2, "Expected 2 excluded gap posts, got \(report.excludedPostCount)")
    precondition(!report.caveatText.isEmpty && report.hasSuggestedRevision)

    let vBefore = analyticsML.currentVersionNumber
    let vCountBefore = analyticsML.versions.count
    let createdVersion = insightsService.applySuggestedRevision(report: report, to: analyticsML)
    precondition(createdVersion != nil && analyticsML.currentVersionNumber == vBefore + 1)
    precondition(analyticsML.versions.count == vCountBefore + 1, "Accepting insight revision must preserve earlier flow versions")

    print("PASS: V1->V2 migration, temporary-session gating, DAG cycle rejection, split moves, resume without repeats, branch isolation, Film Studio cloud resume & sequential local queue, managed media copy survival, 7 connectors & publishing reliability, metered analytics snapshots, and evidence-based insights + flow versioning!")
  }
}

extension MockFilmStudioTransport {
  func setCloudTimeout() { simulateCloudTimeoutOnce = true }
}
