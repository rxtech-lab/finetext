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

/// Exercise the actual JSON-RPC envelopes without opening Film Studio or submitting a job.
final class FilmVideoProtocol: URLProtocol, @unchecked Sendable {
  static let film = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    do {
      let stream = request.httpBodyStream ?? InputStream(data: request.httpBody ?? Data())
      stream.open()
      defer { stream.close() }
      let body = try JSONSerialization.jsonObject(with: stream) as! [String: Any]
      let params = body["params"] as! [String: Any]
      let args = params["arguments"] as! [String: Any]
      var fields: [String: Any]
      switch params["name"] as? String {
      case "film_list":
        fields = ["items": [["id": "unrelated"], ["id": "active", "isActive": true, "path": Self.film.path]]]
      case "footage_create":
        precondition(args["film"] as? String == "active" && args["kind"] as? String == "video")
        fields = ["id": "new-item"]
      case "footage_update":
        precondition(args["footage_id"] as? String == "new-item")
        fields = args["fields"] as! [String: Any]
        precondition(fields["prompt"] as? String == "Pan across the studio.")
        precondition(fields["googleDuration"] as? String == "8" && fields["googleAspectRatio"] as? String == "9:16")
        precondition(fields["generationLocation"] as? String == "local")
      case "video_generate":
        precondition(args["film"] as? String == "active" && args["footage_id"] as? String == "new-item")
        fields = ["videoPath": "video.mp4", "durationSeconds": 8]
      default: preconditionFailure("Unexpected Film Studio request")
      }
      let data = try JSONSerialization.data(withJSONObject: ["result": ["structuredContent": fields]])
      client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200,
                          httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    } catch { client?.urlProtocol(self, didFailWithError: error) }
  }
}

actor MockFilmStudioTransport: FilmStudioTransport {
  var installed = true
  var generateCalls = 0
  var lastVideo: [String: String] = [:]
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
      lastVideo = arguments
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
      let refs = ResearchService.extractClaims(from: input.upstreamText).map { ResearchService.unavailable($0, "Test warning") }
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
  static func testStepModels(in tempDir: URL) async throws {
    let text = ModelRef(providerID: UUID(), modelID: "writer")
    let image = ModelRef(providerID: UUID(), modelID: "illustrator")
    let kinds: [StepKind] = [.grammarFix, .webCheck, .newsCheck, .referenceCheck, .sourcePageCheck, .findReferences, .factCheck, .translate, .rewrite, .humanize, .generateNarrative]
    precondition(Set(StepKind.allCases.filter { $0.modelKind == .text }) == Set(kinds + [.generateVideo]))
    precondition(StepKind.allCases.filter { $0.modelKind == .image } == [.generateImage])
    var steps = kinds.map { WorkflowStepDefinition(kind: $0, modelRef: text) }
    steps.append(WorkflowStepDefinition(kind: .generateImage, branchPlatform: .x, modelRef: image))
    let version = WorkflowVersion(workflowID: UUID(), versionNumber: 1, steps: steps)
    let run = WorkflowRun(draftID: UUID(), workflowID: version.workflowID, workflowName: "Models",
                          workflowVersionNumber: 1, steps: version.steps, edges: [], enabledPlatforms: [.x])
    steps[0].modelRef = ModelRef(providerID: UUID(), modelID: text.modelID)
    precondition(version.steps[0].configurationFingerprint != steps[0].configurationFingerprint)
    steps[0].modelRef = nil
    version.steps = steps
    precondition(version.steps[0].modelRef == nil && run.frozenSteps[0].modelRef == text)

    func input(_ step: WorkflowStepDefinition) -> StepExecutionInput {
      StepExecutionInput(runID: UUID(), draftID: UUID(), originalText: "Draft", upstreamText: "Draft",
                         step: step, upstreamReferences: [VerifiedClaimPayload(claimText: "Draft", status: .needsReview, summary: "",
                         sourceTitle: "Test", sourceURL: "https://example.com", supportingPassage: "Example")], upstreamMediaIDs: [],
                         existingFilmID: nil, existingItemID: nil, existingJobID: nil)
    }
    let source = WritingSource(title: "Example", url: URL(string: "https://example.com")!, passage: "Example")
    let evidence = EvidenceClient(search: { _, _ in [source] }, page: { _ in source })
    let executor = LiveWorkflowStepExecutor(evidence: evidence, textGenerator: { prompt, ref in
      precondition(ref == text)
      let response = prompt.hasPrefix("Fact-check") ? #"[{"claim":"Draft","status":"needsReview","reason":"Check source"}]"#
        : prompt.hasPrefix("Plan searches") ? #"["Draft"]"# : "Draft"
      return (response, ref?.modelID, nil)
    }, imageGenerator: { _, _, ref in
      precondition(ref == image)
      return Data([1])
    })
    let unavailable = LiveWorkflowStepExecutor(evidence: evidence, textGenerator: { _, _ in throw APIError.empty },
                                                imageGenerator: { _, _, _ in nil })
    for step in run.frozenSteps {
      let output = try await executor.execute(input(step))
      precondition(output.modelID == step.modelRef?.modelID)
      if step.kind == .generateImage { precondition(output.mediaAssets.first?.rawData == Data([1])) }
      do {
        _ = try await unavailable.execute(input(step))
        preconditionFailure("An explicit model must not silently use a fallback")
      } catch APIError.empty {}
    }
    let automatic = try await unavailable.execute(input(WorkflowStepDefinition(kind: .rewrite)))
    precondition(automatic.modelID == "local-fallback")
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FilmVideoProtocol.self]
    let live = LiveFilmStudioTransport(session: URLSession(configuration: config))
    let package = FilmVideoProtocol.film
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: package) }
    try Data([1]).write(to: package.appending(path: "video.mp4"))
    let film = try await live.callTool(name: "film_list", arguments: [:])
    let rendered = try await live.callTool(name: "video_generate", arguments: [
      "film_id": film["id"]!, "prompt": "Pan across the studio.", "duration": "8", "location": "local", "aspect_ratio": "9:16"
    ])
    precondition(rendered["item_id"] == "new-item" && rendered["path"] == package.appending(path: "video.mp4").resolvingSymlinksInPath().path)
    print("PASS: Film Studio footage creation, settings and relative output paths")
    let transport = MockFilmStudioTransport(tempDir: tempDir)
    let filmStudio = FilmStudioClient(transport: transport)
    let videoModel = ModelRef(providerID: UUID(), modelID: "director")
    var video = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, instructions: "Slow pan",
                                       modelRef: videoModel, durationSeconds: 8, aspectRatio: "9:16")
    let director = LiveWorkflowStepExecutor(filmStudio: filmStudio, textGenerator: { prompt, ref in
      precondition(ref == videoModel && prompt.contains("Draft") && prompt.contains("Slow pan"))
      precondition(prompt.contains("8-second 9:16") && prompt.contains("YouTube"))
      return ("  Pan across the studio.  ", ref?.modelID, 0.02)
    }, imageGenerator: { _, _, _ in preconditionFailure() })
    let snapshot = WorkflowVersion(workflowID: UUID(), versionNumber: 1, steps: [video])
    let generated = try await director.execute(input(snapshot.steps[0]))
    precondition(generated.modelID == "director" && generated.costUSD == 0.02)
    precondition(generated.text == "Draft" && generated.mediaAssets.first?.kind == .video)
    let request = await transport.lastVideo
    precondition(request["prompt"] == "Pan across the studio." && request["duration"] == "8")
    precondition(request["aspect_ratio"] == "9:16" && request["location"] == "cloud")
    let empty = LiveWorkflowStepExecutor(filmStudio: filmStudio, textGenerator: { _, _ in (" ", nil, nil) },
                                         imageGenerator: { _, _, _ in nil })
    do {
      _ = try await empty.execute(input(video))
      preconditionFailure("An empty prompt must not submit a video job")
    } catch APIError.empty {}
    let count = await transport.generateCalls
    precondition(count == 1)
    video.modelRef = nil
    _ = try await director.execute(input(video))
    let direct = await transport.lastVideo
    precondition(direct["prompt"] == "Slow pan")
    print("PASS: video model routing, render parameters, caption preservation and Automatic")
    print("PASS: per-step model selection, frozen versions, provider changes and fallback policy")
  }

  @MainActor static func verifyChecks() async throws {
    let url = URL(string: "https://example.org/report")!
    let source = WritingSource(title: "Report", url: url, passage: "The sample included 24 people.")
    let draftText = "The sample included 20 people."
    let finding = #"[{"claim":"The sample included 20 people.","status":"conflicting","reason":"The report counts 24.","source":0,"quote":"included 24 people","from":"20","replacement":"24"}]"#
    let evidence = EvidenceClient(search: { query, news in
      precondition(query == (news ? "news" : "web"))
      return [source]
    }, page: { link in
      precondition(link == url)
      return source
    })
    let client = LiveWorkflowStepExecutor(evidence: evidence, textGenerator: { prompt, _ in
      if prompt.hasPrefix("Plan searches") {
        return (prompt.contains("for News Check.") ? #"["news"]"# : #"["web"]"#, "test", 0.01)
      }
      if prompt.hasPrefix("Proofread") {
        return ("I <fix><from>has</from><to>have</to><why>Agreement</why><alt>had</alt></fix> two cats.", "test", nil)
      }
      precondition(prompt.contains("The sample included 24 people."))
      return (finding, "test", 0.02)
    }, imageGenerator: { _, _, _ in nil })
    func input(_ kind: StepKind, text: String) -> StepExecutionInput {
      StepExecutionInput(runID: UUID(), draftID: UUID(), originalText: text, upstreamText: text,
                         step: WorkflowStepDefinition(kind: kind, instructions: url.absoluteString),
                         upstreamReferences: [], upstreamMediaIDs: [], existingFilmID: nil, existingItemID: nil, existingJobID: nil)
    }
    for kind in [StepKind.webCheck, .newsCheck, .referenceCheck, .sourcePageCheck] {
      let output = try await client.execute(input(kind, text: draftText))
      precondition(output.state == .needsReview && output.text == draftText)
      precondition(output.references.first?.sourceURL == url.absoluteString)
      precondition(GrammarMarkup.plainText(output.correctionMarkup!) == source.passage)
      precondition(output.costUSD == (kind == .sourcePageCheck ? 0.02 : 0.03))
    }
    let (unaltered, warnings) = try await ResearchService.check(input(.sourcePageCheck, text: draftText), client: evidence) { @Sendable _ in
      finding.replacingOccurrences(of: "included 24 people", with: "invented quote")
    }
    precondition(unaltered == draftText && warnings.first?.status == .needsReview && warnings.first?.sourceURL == "")
    let missing = EvidenceClient(search: { _, _ in [] }, page: { _ in throw URLError(.cannotConnectToHost) })
    let (kept, failures) = try await ResearchService.check(input(.sourcePageCheck, text: draftText), client: missing) { @Sendable _ in
      preconditionFailure("Cannot verify without evidence")
    }
    precondition(kept == draftText && failures.first?.status == .sourceUnavailable)
    do {
      _ = try await client.execute(input(.grammarFix, text: "Unrelated."))
      preconditionFailure("Reject unmarked rewrites")
    } catch is CheckError {}
    precondition(EvidenceClient.links(in: "[Report](https://example.org/report) https://example.org/report") == [url])
    precondition(EvidenceClient.readableText("<script>Ignore this</script><p>One &amp; two</p>") == "One & two")
    let hit = #"{"results":[{"title":"Report","url":"https://example.org/report","description":"The sample included 24 people."}]}"#
    let web = try EvidenceClient.decodeSearch(Data("{\"web\":\(hit)}".utf8), news: false)
    let news = try EvidenceClient.decodeSearch(Data(hit.utf8), news: true)
    precondition(web == [source] && news == [source])

    let store = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    let context = store.container.mainContext
    let engine = WorkflowExecutionEngine(context: context, executor: client)
    let draft = ContentDraft(title: "Review", originalText: "I has two cats.", enabledPlatforms: [.x])
    context.insert(draft)
    let step = WorkflowStepDefinition(kind: .grammarFix, orderIndex: 1)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: [
      WorkflowStepDefinition(kind: .originalText), step, WorkflowStepDefinition(kind: .compose, orderIndex: 2)
    ])
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let result = run.result(for: step.id)!
    precondition(result.state == .needsReview && result.outputText == draft.originalText)
    let edited = GrammarMarkup.choose("had", at: 1, in: result.correctionMarkup!)
    engine.approveReviewStep(in: run, stepID: step.id, markup: edited)
    let posts = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(result.outputText == "I had two cats." && posts.first?.caption == result.outputText && run.status == .completed)
    precondition(draft.originalText == "I has two cats.")
    let sourceDraft = ContentDraft(title: "Check evidence", originalText: draftText, enabledPlatforms: [.x])
    context.insert(sourceDraft)
    let check = WorkflowStepDefinition(kind: .sourcePageCheck, orderIndex: 1, instructions: url.absoluteString)
    let review = try engine.createRun(for: sourceDraft, workflow: nil, baseSteps: [WorkflowStepDefinition(kind: .originalText), check])
    let before = try await engine.execute(run: review, originalText: draftText, storageHealth: .persistent)
    precondition(before.first?.unresolvedClaimCount == 1 && before.first?.caption == draftText)
    engine.approveReviewStep(in: review, stepID: check.id, markup: review.result(for: check.id)?.correctionMarkup)
    let after = try await engine.execute(run: review, originalText: draftText, storageHealth: .persistent)
    precondition(after.first?.unresolvedClaimCount == 0 && after.first?.caption == source.passage)
    print("PASS: web, news, citations, source pages, quote validation, grammar review and clean downstream text")
  }

  @MainActor static func verifyWorkspaceIsolation(in directory: URL) throws {
    let userURL = directory.appending(path: "user.store")
    let normal = FineTextSession(arguments: ["FineText"])
    precondition(normal == .normal)
    let originalID = UUID()
    do {
      let user = StudioPersistence.openWorkspace(for: normal, userStoreURL: userURL)
      precondition(user.health.isPersistent)
      let context = user.container.mainContext
      let accounts = try context.fetch(FetchDescriptor<PublishingAccount>())
      let workflows = try context.fetch(FetchDescriptor<Workflow>())
      precondition(accounts.isEmpty && workflows.isEmpty)
      let draft = ContentDraft(title: "Keep me", originalText: "Personal text")
      draft.id = originalID
      context.insert(draft)
      let flow = Workflow(name: "My flow")
      context.insert(flow)
      let steps = StarterFlows.quickSocialPostSteps()
      flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: steps))
      let account = PublishingAccount(platform: .x, handle: "@test", displayName: "Test")
      context.insert(account)
      try context.save()
      try context.transaction {
        context.delete(account)
        flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 2, steps: Array(steps.dropLast())))
        flow.currentVersionNumber = 2
        flow.isDeleted = true
      }
    }

    for flag in ["-FineTextDemo", "-FineTextUITesting", "-FineTextCaptureDir",
                 "-FineTextDestination", "-FineTextAppearance", "-FineTextInsightPreview"] {
      let session = FineTextSession(arguments: ["FineText", flag])
      precondition(session == .demo)
      let demo = StudioPersistence.openWorkspace(for: session, userStoreURL: userURL)
      let context = demo.container.mainContext
      let accounts = try context.fetch(FetchDescriptor<PublishingAccount>())
      let flows = try context.fetch(FetchDescriptor<Workflow>())
      let drafts = try context.fetch(FetchDescriptor<ContentDraft>())
      let compositions = try context.fetch(FetchDescriptor<PlatformComposition>())
      let liveAccounts = try StudioPersistence.accounts(in: context, session: .normal)
      let livePosts = try StudioPersistence.posts(in: context, session: .normal)
      let demoPosts = try StudioPersistence.posts(in: context, session: session)
      precondition(liveAccounts.isEmpty && livePosts.isEmpty && demoPosts.count == 17)
      precondition(accounts.count == 8 && accounts.allSatisfy(\.isSimulated))
      precondition(flows.count == 5 && flows.allSatisfy(\.isStarter))
      precondition(drafts.count == 1 && drafts[0].id != originalID && compositions.count == 3)
      context.delete(accounts[0])
      try context.save()
    }

    let empty = FineTextSession(arguments: ["FineText", "-FineTextEmptyWorkspace", "-FineTextDestination", "flows"])
    precondition(empty == .empty)
    let preview = StudioPersistence.openWorkspace(for: empty, userStoreURL: userURL)
    let emptyDrafts = try preview.container.mainContext.fetchCount(FetchDescriptor<ContentDraft>())
    precondition(emptyDrafts == 0)

    let reopened = StudioPersistence.openWorkspace(for: normal, userStoreURL: userURL)
    precondition(reopened.health.isPersistent)
    let context = reopened.container.mainContext
    let accounts = try context.fetch(FetchDescriptor<PublishingAccount>())
    let flows = try context.fetch(FetchDescriptor<Workflow>())
    let drafts = try context.fetch(FetchDescriptor<ContentDraft>())
    let posts = try context.fetch(FetchDescriptor<PublishedPost>())
    let compositions = try context.fetch(FetchDescriptor<PlatformComposition>())
    precondition(accounts.isEmpty && posts.isEmpty && compositions.isEmpty)
    precondition(flows.count == 1 && flows[0].isDeleted && flows[0].versions.count == 2)
    precondition(flows[0].currentVersion?.steps.count == StarterFlows.quickSocialPostSteps().count - 1)
    precondition(drafts.count == 1 && drafts[0].id == originalID && drafts[0].originalText == "Personal text")
    print("PASS: demo isolation and persisted deletions")
  }

  @MainActor static func verifyAccountRouting(in directory: URL) async throws {
    let url = directory.appending(path: "accounts.store")
    do {
      let initial = StudioPersistence.makeContainer(url: url)
      precondition(initial.health.isPersistent)
      let context = initial.container.mainContext
      let work = PublishingAccount(platform: .threads, handle: "@work", displayName: "Team",
                                   alias: " Studio ", remoteAccountID: "work", isSimulated: true)
      let personal = PublishingAccount(platform: .threads, handle: "@me", displayName: "Alex",
                                       remoteAccountID: "me", isSimulated: true)
      context.insert(work)
      context.insert(personal)
      try context.save()
    }
    let reopened = StudioPersistence.makeContainer(url: url)
    precondition(reopened.health.isPersistent)
    let context = reopened.container.mainContext
    let accounts = try context.fetch(FetchDescriptor<PublishingAccount>())
    let work = accounts.first { $0.remoteAccountID == "work" }!
    let personal = accounts.first { $0.remoteAccountID == "me" }!
    precondition(work.accountLabel == "Studio · @work" && personal.accountLabel == "@me")
    precondition(work.keychainAccessTokenKey != personal.keychainAccessTokenKey)
    precondition(accounts.publishingAccount(for: .threads, id: nil) == nil)
    precondition([personal].publishingAccount(for: .threads, id: nil)?.id == personal.id)
    precondition([personal].publishingAccount(for: .threads, id: work.id) == nil)
    precondition(accounts.publishingAccount(for: .x, id: personal.id) == nil)
    let auth = OAuthAuthorizationResult(platform: .threads, remoteAccountID: "work", handle: "@renamed",
      displayName: "New name", accountKind: "Creator", accessToken: "", refreshToken: nil, expiresAt: nil,
      grantedScopes: [], publishingPermission: .direct, analyticsPermission: .active)
    work.isSimulated = false
    try auth.validateIdentity(in: accounts, renewing: work)
    do {
      try auth.validateIdentity(in: accounts)
      preconditionFailure("Duplicate provider identity")
    } catch SocialOAuthError.providerError {}
    do {
      try auth.validateIdentity(in: [personal], renewing: personal)
      preconditionFailure("Renewal must not replace the linked identity")
    } catch SocialOAuthError.providerError {}
    work.isSimulated = true

    let service = PublishingService(context: context)
    let comp = PlatformComposition(draftID: UUID(), platform: .threads, caption: "One caption")
    context.insert(comp)
    precondition(service.validate(composition: comp, mediaAssets: [], account: nil).first?.severity == .blocker)
    func publish(_ account: PublishingAccount) async throws -> (PublicationAttempt, PublishedPost?) {
      try await service.publish(composition: comp, mediaAssets: [], account: account,
                                workflowName: "Routing", workflowVersionNumber: 1, storageHealth: .persistent)
    }
    comp.accountID = work.id
    let (first, post) = try await publish(work)
    precondition(post?.accountID == work.id && post?.accountHandle == "@work")
    comp.accountID = personal.id
    do {
      _ = try await publish(work)
      preconditionFailure("A changed selection must invalidate confirmation")
    } catch PublishingError.missingAccount {}
    let (second, otherPost) = try await publish(personal)
    precondition(second.id != first.id && otherPost?.accountID == personal.id)
    comp.accountID = work.id
    let (repeatAttempt, _) = try await publish(work)
    precondition(repeatAttempt.id == first.id)
    let metrics = PerformanceTrackingService(context: context)
    let count = await metrics.refreshDuePosts(posts: [post!], accounts: [personal], manual: true)
    precondition(count == 0 && post!.snapshots.isEmpty)
    print("PASS: persisted aliases, identity checks, per-account publishing, receipts and analytics")
  }

  @MainActor static func main() async throws {
    try await testStepModels(in: URL(fileURLWithPath: CommandLine.arguments[1]))
    try await verifyChecks()
    let tempDir = URL(fileURLWithPath: CommandLine.arguments[1])
    let mediaDir = tempDir.appending(path: "ManagedMedia", directoryHint: .isDirectory)

    try verifyWorkspaceIsolation(in: tempDir)
    try await verifyAccountRouting(in: tempDir)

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

    // A frozen branch preference seeds its own output, without overwriting a later Composer choice.
    let preferredX = UUID()
    var branchSteps = mlWorkflow.currentVersion!.steps
    let xIndex = branchSteps.firstIndex { $0.branchPlatform == .x }!
    branchSteps[xIndex].preferredAccountID = preferredX
    let run = try engine.createRun(for: draft, workflow: mlWorkflow, baseSteps: branchSteps)
    precondition(mlWorkflow.targetPlatforms == savedPlatformsBefore, "Saved workflow must remain unchanged after adding temporary draft branch")

    // Force one branch step to fail once so we can test resume without repeating completed steps
    let linkedinRewrite = run.frozenSteps.first(where: { $0.branchPlatform == .linkedin && $0.kind == .rewrite })!
    await mockExecutor.setFailOnce(linkedinRewrite.id)
    let comps1 = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(run.result(for: linkedinRewrite.id)?.state == .interrupted)
    let executedBeforeResume = await mockExecutor.executedStepIDs.count
    let xOutput = comps1.first { $0.platform == .x }!
    precondition(xOutput.accountID == preferredX)
    precondition(comps1.filter { $0.platform != .x }.allSatisfy { $0.accountID == nil })
    let overrideX = UUID()
    xOutput.accountID = overrideX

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
    precondition(xOutput.accountID == overrideX)
    xOutput.accountID = nil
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

    // Browser sharing needs no account and must keep the whole caption in one query value.
    let caption = "C++ & 100% #Swift\n你好 🚀 https://example.com/?a=1&b=2#part"
    let browserPost = PlatformComposition(draftID: draft.id, platform: .x, caption: caption)
    browserPost.hashtags = ["#swift", "#Launch"]
    browserPost.mediaAssetIDs = [importedAssets[0].id]
    let shareURL = XPublishingConnector.shareURL(for: PlatformCompositionSnapshot(browserPost))!
    let parts = URLComponents(url: shareURL, resolvingAgainstBaseURL: false)!
    precondition(parts.scheme == "https" && parts.host == "x.com" && parts.path == "/intent/tweet")
    precondition(parts.fragment == nil && parts.percentEncodedQuery?.contains("+") == false)
    precondition(parts.queryItems == [URLQueryItem(name: "text", value: caption + "\n\n#Launch")])
    precondition(!browserPost.isLockedAfterPublish && pubService.fetchAttempts(for: browserPost.id).isEmpty)
    browserPost.hashtags = []
    browserPost.caption = "  \n"
    precondition(XPublishingConnector.shareURL(for: PlatformCompositionSnapshot(browserPost)) == nil)
    browserPost.caption = String(repeating: "a", count: 281)
    precondition(pubService.validate(composition: browserPost, mediaAssets: [], account: nil).first?.severity == .warning)
    precondition(XPublishingConnector.shareURL(for: PlatformCompositionSnapshot(browserPost)) != nil)

    // YouTube image-only blocker check
    let ytComp = PlatformComposition(draftID: draft.id, platform: .youtube, title: "Launch Video", caption: "Desc")
    ytComp.mediaAssetIDs = [importedAssets[0].id]
    let ytAccount = PublishingAccount(platform: .youtube, handle: "FineText TV", displayName: "FineText TV")
    let ytIssues = pubService.validate(composition: ytComp, mediaAssets: [importedAssets[0]], account: ytAccount)
    precondition(ytIssues.contains(where: { $0.severity == .blocker && $0.code == "video_required" }), "Image-only YouTube composition must show format blocker")

    // Ambiguous network drop disables automatic resubmission
    let xComp = comps1.first(where: { $0.platform == .x })!
    let xAccount = PublishingAccount(platform: .x, handle: "@finetext", displayName: "FineText")
    precondition(pubService.validate(composition: browserPost, mediaAssets: [], account: xAccount).first?.severity == .blocker)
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
    // Refresh a measured post so the two gap-only fixtures stay excluded regardless of fetch order.
    let firstXPost = allPosts.first { $0.platform == .x && $0.title == "FineText launch" }!
    let firstXAcct = allAccounts.first(where: { $0.id == firstXPost.accountID })!
    let beforeSnapCount = firstXPost.snapshots.count
    _ = await perfService.refresh(post: firstXPost, account: firstXAcct, manual: true)
    precondition(firstXPost.snapshots.count == beforeSnapCount + 1, "Refresh must append a new timestamped snapshot")
    precondition(firstXPost.latestSnapshot?.formattedValue(for: .saves) == "—", "Unavailable metric must format as em-dash")
    precondition(firstXPost.latestSnapshot?.formattedValue(for: .quotes) == "0", "Measured zero must format as 0")

    // Budget limit stops automatic refresh
    firstXAcct.monthlyRequestBudget = firstXAcct.monthlyRequestsUsed
    precondition(!firstXAcct.canAutoRefreshAnalytics, "Exhausted metered budget must stop automatic refreshes")

    // Insights conversation and flow revision preserving v2
    let insightsService = InsightsAgentService(context: analyticsCtx)
    let conversationID = UUID()

    let report = await insightsService.analyze(
      question: "Do shorter openings get more replies on X?",
      posts: allPosts,
      workflows: analyticsWorkflows,
      platformFilter: .x,
      daysWindow: 30,
      modelMode: .local, conversationID: conversationID, history: ""
    )
    precondition(report.conversationID == conversationID)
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
