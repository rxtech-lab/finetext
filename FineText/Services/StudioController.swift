import AppKit
import Foundation
import SwiftData

/// Primary navigation destinations in FineText's three-column main window.
enum StudioDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
  case newText
  case drafts
  case menuBarHistory
  case flows
  case mediaLibrary
  case composer
  case published
  case insights
  case accounts

  var id: String { rawValue }

  var title: String {
    switch self {
    case .newText: "Editor"
    case .drafts: "Drafts"
    case .menuBarHistory: LocalizableKey.menuBarHistory.string
    case .flows: "Flows"
    case .mediaLibrary: "Media Library"
    case .composer: "Composer"
    case .published: "Published"
    case .insights: "Insights"
    case .accounts: "Accounts"
    }
  }

  var symbolName: String {
    switch self {
    case .newText: "square.and.pencil"
    case .drafts: "doc.on.doc"
    case .menuBarHistory: "clock.arrow.circlepath"
    case .flows: "arrow.triangle.branch"
    case .mediaLibrary: "photo.on.rectangle.angled"
    case .composer: "paperplane"
    case .published: "checkmark.circle"
    case .insights: "chart.line.uptrend.xyaxis"
    case .accounts: "person.crop.circle"
    }
  }
}

/// Central `@Observable` controller for FineText's full desktop workspace.
/// Separates draft/flow/publishing/insights state from the compact menu bar `Workspace`.
@MainActor @Observable final class StudioController {
  let context: ModelContext
  let workspace: Workspace
  private(set) var storageHealth: StorageHealth
  let filmStudio: FilmStudioClient
  let workflowEngine: WorkflowExecutionEngine
  let publishingService: PublishingService
  let performanceService: PerformanceTrackingService
  let insightsService: InsightsAgentService

  var selectedDestination: StudioDestination = .newText {
    didSet {
      // Browsing the saved flows library doesn't change the editor's assigned flow.
      if selectedDestination == .newText, let draft = activeDraft {
        selectedWorkflowID = draft.selectedWorkflowID
      }
    }
  }
  var activeDraft: ContentDraft?
  var activeRun: WorkflowRun?
  var selectedWorkflowID: UUID?
  var selectedStepID: UUID?
  var selectedCompositionPlatform: PublishingPlatform = .x
  var selectedPublishedPostID: UUID?

  // Overlay status feedback (required by UI design guidelines for all CUD/action updates)
  var actionOverlay: ActionStatusOverlay?
  var missingFilmStudioAlertBranch: String?
  var showStorageRecoveryError: String?

  // Cached queries refreshed on mutation
  private(set) var drafts: [ContentDraft] = []
  private(set) var workflows: [Workflow] = []
  private(set) var runs: [WorkflowRun] = []
  private(set) var mediaAssets: [MediaAsset] = []
  private(set) var compositions: [PlatformComposition] = []
  private(set) var accounts: [PublishingAccount] = []
  private(set) var attempts: [PublicationAttempt] = []
  private(set) var publishedPosts: [PublishedPost] = []
  private(set) var insightReports: [InsightReport] = []
  private(set) var researchReferences: [ResearchReference] = []

  init(
    container: ModelContainer,
    storageHealth: StorageHealth,
    workspace: Workspace,
    filmStudio: FilmStudioClient = FilmStudioClient()
  ) {
    self.context = container.mainContext
    self.storageHealth = storageHealth
    self.workspace = workspace
    self.filmStudio = filmStudio

    let liveExecutor = LiveWorkflowStepExecutor(
      filmStudio: filmStudio,
      textGenerator: { [weak workspace] prompt, modelRef in
        guard let workspace else { return ("", nil, nil) }
        return try await Self.runTextGeneration(workspace: workspace, prompt: prompt, modelRef: modelRef)
      },
      imageGenerator: { [weak workspace] prompt, aspectRatio, modelRef in
        guard let workspace else { return nil }
        return try await Self.runImageGeneration(workspace: workspace, prompt: prompt, aspectRatio: aspectRatio, modelRef: modelRef)
      }
    )

    self.workflowEngine = WorkflowExecutionEngine(context: container.mainContext, executor: liveExecutor)
    self.publishingService = PublishingService(context: container.mainContext)
    self.performanceService = PerformanceTrackingService(context: container.mainContext)
    self.insightsService = InsightsAgentService(context: container.mainContext)

    StarterFlows.seedIfNeeded(in: container.mainContext)
    PerformanceTrackingService.seedDemoDataIfNeeded(in: container.mainContext)
    reloadAll()

    // Ensure there is an initial ready draft on launch
    if let firstDraft = drafts.first {
      activeDraft = firstDraft
      selectedWorkflowID = firstDraft.selectedWorkflowID ?? activeWorkflows.first?.id
      if let runID = firstDraft.latestRunID {
        activeRun = runs.first { $0.id == runID }
      }
    } else {
      let starter = activeWorkflows.first { $0.name == "Multilingual Launch" } ?? activeWorkflows.first
      let initial = ContentDraft(
        title: "Product announcement",
        originalText: "Today we're introducing a new way to create and publish content across platforms with reusable FineText flows.",
        workflowID: starter?.id,
        enabledPlatforms: starter?.targetPlatforms ?? [.x, .linkedin, .youtube]
      )
      initial.selectedWorkflowVersionNumber = starter?.currentVersionNumber
      context.insert(initial)
      // Seed an initial realistic multi-platform Composer batch (X ready, YouTube needs video, TikTok export-only)
      let xComp = PlatformComposition(
        draftID: initial.id,
        platform: .x,
        caption: "Today we're launching FineText flows — turn one draft into localized posts across X, LinkedIn, and YouTube without repeating work.",
        languageCode: "en",
        translationTimingRaw: TranslationTiming.translateFirst.rawValue
      )
      xComp.accountID = accounts.first(where: { $0.platform == .x })?.id
      xComp.selectedForPublish = true
      let ytComp = PlatformComposition(
        draftID: initial.id,
        platform: .youtube,
        title: "FineText Flows — Multilingual Product Launch",
        caption: "Watch how FineText turns one product announcement into localized posts, narration, and platform-ready videos.",
        languageCode: "ja",
        translationTimingRaw: TranslationTiming.translateFirst.rawValue
      )
      ytComp.accountID = accounts.first(where: { $0.platform == .youtube })?.id
      ytComp.selectedForPublish = false
      let ttComp = PlatformComposition(
        draftID: initial.id,
        platform: .tiktok,
        caption: "One draft, three localized channels with FineText reusable flows. #FineText #MacApps",
        languageCode: "en",
        translationTimingRaw: TranslationTiming.none.rawValue
      )
      ttComp.accountID = accounts.first(where: { $0.platform == .tiktok })?.id
      ttComp.selectedForPublish = false
      context.insert(xComp)
      context.insert(ytComp)
      context.insert(ttComp)
      try? context.save()
      reloadAll()
      activeDraft = initial
      selectedWorkflowID = starter?.id
    }

    if selectedPublishedPostID == nil {
      selectedPublishedPostID = publishedPosts.first(where: { $0.title == "FineText launch" })?.id ?? publishedPosts.first?.id
    }
  }

  var activeWorkflows: [Workflow] {
    workflows.filter { !$0.isDeleted }.sorted { ($0.lastUsedAt ?? $0.updatedAt) > ($1.lastUsedAt ?? $1.updatedAt) }
  }

  var selectedWorkflow: Workflow? {
    if let id = selectedWorkflowID, let match = workflows.first(where: { $0.id == id && !$0.isDeleted }) {
      return match
    }
    return activeWorkflows.first
  }

  func reloadAll() {
    drafts = (try? context.fetch(FetchDescriptor<ContentDraft>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
    workflows = (try? context.fetch(FetchDescriptor<Workflow>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
    runs = (try? context.fetch(FetchDescriptor<WorkflowRun>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
    mediaAssets = (try? context.fetch(FetchDescriptor<MediaAsset>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
    compositions = (try? context.fetch(FetchDescriptor<PlatformComposition>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
    accounts = (try? context.fetch(FetchDescriptor<PublishingAccount>(sortBy: [SortDescriptor(\.connectedAt, order: .forward)]))) ?? []
    attempts = (try? context.fetch(FetchDescriptor<PublicationAttempt>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
    publishedPosts = (try? context.fetch(FetchDescriptor<PublishedPost>(sortBy: [SortDescriptor(\.publishedAt, order: .reverse)]))) ?? []
    insightReports = (try? context.fetch(FetchDescriptor<InsightReport>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
    researchReferences = (try? context.fetch(FetchDescriptor<ResearchReference>(sortBy: [SortDescriptor(\.createdAt, order: .forward)]))) ?? []
  }

  // MARK: - Overlay feedback

  func showOverlay(_ message: String, symbol: String, isWorking: Bool = false, isError: Bool = false) {
    actionOverlay = ActionStatusOverlay(message: message, symbol: symbol, isWorking: isWorking, isError: isError)
    if !isWorking {
      isError ? Haptics.failure() : Haptics.success()
      let id = actionOverlay?.id
      Task {
        try? await Task.sleep(for: .seconds(2.2))
        if actionOverlay?.id == id { actionOverlay = nil }
      }
    }
  }

  func clearOverlay() {
    actionOverlay = nil
  }

  // MARK: - Storage health & draft export

  func simulateStorageFailureToggle() {
    if storageHealth.isPersistent {
      storageHealth = .temporary(reason: "Simulated persistent store failure.")
      showOverlay("Switched to temporary session mode", symbol: "exclamationmark.triangle", isError: true)
    } else {
      storageHealth = .persistent
      showOverlay("Local storage recovered", symbol: "checkmark.circle")
    }
  }

  func retryPersistentStorage() {
    let check = StudioPersistence.makeContainer()
    storageHealth = check.health
    if check.health.isPersistent {
      showOverlay("Persistent storage restored", symbol: "checkmark.circle")
    } else {
      showOverlay("Storage still unavailable — export your draft to keep changes", symbol: "exclamationmark.triangle", isError: true)
    }
  }

  func exportDraft(_ draft: ContentDraft) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.plainText]
    panel.nameFieldStringValue = "\(draft.displayTitle).md"
    panel.canCreateDirectories = true
    NSApp.activate()
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try draft.exportMarkdown().write(to: url, atomically: true, encoding: .utf8)
      showOverlay("Draft exported to \(url.lastPathComponent)", symbol: "square.and.arrow.up")
    } catch {
      showOverlay("Export failed: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
    }
  }

  // MARK: - Draft CRUD

  func createNewDraft(from session: RefinementSession? = nil) {
    let wf = selectedWorkflow
    let draft = ContentDraft(
      title: session?.title ?? "",
      originalText: session?.originalText ?? "",
      workflowID: wf?.id,
      enabledPlatforms: wf?.targetPlatforms ?? [.x, .linkedin, .youtube]
    )
    draft.selectedWorkflowVersionNumber = wf?.currentVersionNumber
    draft.legacySessionID = session?.id
    context.insert(draft)
    do {
      try context.save()
    } catch {
      // Cancel only this insert. Quick Edit can have unsaved changes in the same context.
      context.delete(draft)
      showOverlay("Couldn’t create draft: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return
    }
    drafts.insert(draft, at: 0)
    activeDraft = draft
    activeRun = nil
    selectedDestination = .newText
    showOverlay(session == nil ? "Created a draft" : "Created a draft from Menu Bar History", symbol: "doc.on.doc")
  }

  /// Keep the cached draft list in edit order without refetching the store on every keystroke.
  func markDraftEdited(_ draft: ContentDraft) {
    draft.updatedAt = .now
    guard drafts.first?.id != draft.id, let index = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
    drafts.remove(at: index)
    drafts.insert(draft, at: 0)
  }

  func saveDraft(_ draft: ContentDraft, successMessage: String? = nil) {
    markDraftEdited(draft)
    do {
      try context.save()
      let message = storageHealth.isPersistent ? "Draft saved locally" : "Draft updated in temporary session"
      showOverlay(successMessage ?? message, symbol: "checkmark.circle")
    } catch {
      showOverlay("Couldn’t save draft: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
    }
  }

  func deleteDraft(_ draft: ContentDraft) {
    if activeDraft?.id == draft.id {
      activeDraft = nil
      activeRun = nil
    }
    context.delete(draft)
    try? context.save()
    reloadAll()
    showOverlay("Draft deleted", symbol: "trash")
  }

  // MARK: - Workflow CRUD & Versioning

  @discardableResult
  func createWorkflow(name: String, summary: String, platforms: [PublishingPlatform], translateBeforeSplit: Bool, languageCode: String?) -> Workflow {
    let wf = Workflow(name: name.trimmed.isEmpty ? "Untitled Flow" : name.trimmed, summary: summary.trimmed)
    var steps: [WorkflowStepDefinition] = [
      WorkflowStepDefinition(kind: .originalText, title: "Original text", orderIndex: 0)
    ]
    var sharedIdx = 1
    if translateBeforeSplit, let lang = languageCode, !lang.isEmpty {
      steps.append(WorkflowStepDefinition(kind: .translate, title: "Translate → \(Language.named(code: lang).name)", orderIndex: sharedIdx, targetLanguageCode: lang))
      sharedIdx += 1
    }
    let resolvedPlatforms = platforms.isEmpty ? [.x, .linkedin] : platforms
    steps.append(WorkflowStepDefinition(kind: .splitByPlatform, title: "Split by platform", orderIndex: sharedIdx, splitPlatforms: resolvedPlatforms))
    for platform in resolvedPlatforms {
      var order = 0
      steps.append(WorkflowStepDefinition(kind: .rewrite, title: "Rewrite", branchPlatform: platform, orderIndex: order, instructions: "Adapt for \(platform.displayName).", presetID: platform.defaultPresetID))
      order += 1
      if !translateBeforeSplit, let lang = languageCode, !lang.isEmpty {
        steps.append(WorkflowStepDefinition(kind: .translate, title: "Translate → \(Language.named(code: lang).name)", branchPlatform: platform, orderIndex: order, targetLanguageCode: lang))
      }
    }
    let version = WorkflowVersion(workflowID: wf.id, versionNumber: 1, changeNote: "Created flow", steps: steps)
    wf.versions.append(version)
    context.insert(wf)
    try? context.save()
    reloadAll()
    selectedWorkflowID = wf.id
    showOverlay("Created flow “\(wf.name)”", symbol: "arrow.triangle.branch")
    return wf
  }

  @discardableResult
  func saveNewVersion(of workflow: Workflow, steps: [WorkflowStepDefinition], changeNote: String) -> WorkflowVersion {
    let nextNum = workflow.currentVersionNumber + 1
    let version = WorkflowVersion(
      workflowID: workflow.id,
      versionNumber: nextNum,
      changeNote: changeNote.trimmed.isEmpty ? "Updated steps" : changeNote.trimmed,
      steps: steps
    )
    workflow.versions.append(version)
    workflow.currentVersionNumber = nextNum
    workflow.updatedAt = .now
    try? context.save()
    reloadAll()
    showOverlay("Saved \(workflow.name) v\(nextNum)", symbol: "checkmark.circle")
    return version
  }

  @discardableResult
  func duplicateWorkflow(_ source: Workflow) -> Workflow {
    let copy = Workflow(name: "\(source.name) Copy", summary: source.summary)
    let steps = source.currentVersion?.steps ?? []
    let version = WorkflowVersion(workflowID: copy.id, versionNumber: 1, changeNote: "Duplicated from \(source.name) v\(source.currentVersionNumber)", steps: steps)
    copy.versions.append(version)
    context.insert(copy)
    try? context.save()
    reloadAll()
    showOverlay("Duplicated “\(source.name)”", symbol: "plus.square.on.square")
    return copy
  }

  func restoreVersion(_ version: WorkflowVersion, in workflow: Workflow) {
    _ = saveNewVersion(of: workflow, steps: version.steps, changeNote: "Restored from v\(version.versionNumber)")
  }

  func deleteWorkflow(_ workflow: Workflow) {
    // Soft-delete preserves historical drafts, runs, and published posts.
    workflow.isDeleted = true
    workflow.updatedAt = .now
    try? context.save()
    reloadAll()
    if selectedWorkflowID == workflow.id {
      selectedWorkflowID = activeWorkflows.first?.id
    }
    showOverlay("Removed “\(workflow.name)” from library", symbol: "trash")
  }

  // MARK: - Running Flows

  func runFlowForActiveDraft() async {
    guard let draft = activeDraft else { return }
    let wf = selectedWorkflow
    let baseSteps = wf?.currentVersion?.steps ?? StarterFlows.multilingualLaunchSteps()

    guard storageHealth.isPersistent else {
      showOverlay("Paid generation is paused in a temporary session. Recover storage or export your draft.", symbol: "exclamationmark.triangle", isError: true)
      return
    }

    showOverlay("Running \(wf?.name ?? "Flow")…", symbol: "play.circle", isWorking: true)
    let progressID = actionOverlay?.id
    do {
      let run = try workflowEngine.createRun(for: draft, workflow: wf, baseSteps: baseSteps)
      runs.insert(run, at: 0)
      activeRun = run
      selectedDestination = .flows
      _ = try await workflowEngine.execute(run: run, originalText: draft.originalText, storageHealth: storageHealth)
      reloadAll()
      // A different draft or run may have been opened while this one was executing.
      guard activeRun?.id == run.id else {
        if actionOverlay?.id == progressID { clearOverlay() }
        return
      }

      if run.stepResults.contains(where: { $0.errorMessage?.contains("Film Studio") == true }) {
        let missingBranch = run.stepResults.first(where: { $0.errorMessage?.contains("Film Studio") == true })?.branchPlatform?.displayName ?? "Media"
        missingFilmStudioAlertBranch = missingBranch
      }

      showOverlay("Flow run updated (\(run.completedStepCount) of \(run.totalActiveStepCount) complete)", symbol: "checkmark.circle")
    } catch {
      showOverlay(error.localizedDescription, symbol: "xmark.octagon", isError: true)
    }
  }

  func resumeRun(_ run: WorkflowRun) async {
    guard let draft = drafts.first(where: { $0.id == run.draftID }) else { return }
    showOverlay("Resuming \(run.workflowName)…", symbol: "play.circle", isWorking: true)
    do {
      _ = try await workflowEngine.execute(run: run, originalText: draft.originalText, storageHealth: storageHealth)
      reloadAll()
      showOverlay("Resumed run (\(run.completedStepCount)/\(run.totalActiveStepCount) complete)", symbol: "checkmark.circle")
    } catch {
      showOverlay(error.localizedDescription, symbol: "xmark.octagon", isError: true)
    }
  }

  func pauseActiveRun() {
    workflowEngine.isPaused = true
    activeRun?.status = .paused
    try? context.save()
    reloadAll()
    showOverlay("Paused new steps. Existing external jobs continue running.", symbol: "pause.circle")
  }

  // MARK: - Composer & Publishing

  func compositions(for runID: UUID?) -> [PlatformComposition] {
    guard let draft = activeDraft else { return [] }
    let order = Dictionary(uniqueKeysWithValues: PublishingPlatform.allCases.enumerated().map { ($1, $0) })
    return compositions
      .filter { $0.draftID == draft.id && $0.runID == runID }
      .sorted { (order[$0.platform] ?? 99) < (order[$1.platform] ?? 99) }
  }

  func applyRewritePreset(to composition: PlatformComposition, presetID: String, tone: Tone) async {
    showOverlay("Rewriting \(composition.platform.displayName) caption…", symbol: "wand.and.sparkles", isWorking: true)
    let presetPrompt = workspace.presets.entry(id: presetID)?.preset.template ?? "Rewrite for \(composition.platform.displayName) in a \(tone.rawValue) tone."
    let prompt = """
    Rewrite ONLY this \(composition.platform.displayName) caption using tone \(tone.rawValue).
    Guidelines: \(presetPrompt)
    Return only the updated caption.

    \(composition.caption)
    """
    let generated = try? await Self.runTextGeneration(workspace: workspace, prompt: prompt, modelRef: nil)
    composition.prepareForEdit()
    if let text = generated?.text, !text.trimmed.isEmpty {
      composition.caption = Prompts.clean(text)
    } else {
      composition.caption = "[\(tone.rawValue.capitalized)] \(composition.caption)"
    }
    composition.lastPresetID = presetID
    try? context.save()
    reloadAll()
    showOverlay("Updated \(composition.platform.displayName) caption (media unchanged)", symbol: "checkmark.circle")
  }

  func publishSelected(compositions selected: [PlatformComposition]) async {
    guard storageHealth.isPersistent else {
      showOverlay(PublishingError.temporaryStorageBlocksPublishing.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
      return
    }
    showOverlay("Publishing \(selected.count) post\(selected.count == 1 ? "" : "s")…", symbol: "paperplane.fill", isWorking: true)
    var successCount = 0
    var failures: [String] = []
    let wfName = activeRun?.workflowName ?? selectedWorkflow?.name ?? "Custom Flow"
    let wfVersion = activeRun?.workflowVersionNumber ?? selectedWorkflow?.currentVersionNumber ?? 1

    for comp in selected {
      let account = accounts.first(where: { $0.id == comp.accountID }) ?? accounts.first(where: { $0.platform == comp.platform })
      guard let account else {
        failures.append("\(comp.platform.displayName): no connected account")
        continue
      }
      let attached = mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) }
      do {
        let (attempt, post) = try await publishingService.publish(
          composition: comp,
          mediaAssets: attached,
          account: account,
          workflowName: wfName,
          workflowVersionNumber: wfVersion,
          storageHealth: storageHealth
        )
        if post != nil || attempt.state == .published {
          successCount += 1
        } else if let msg = attempt.errorMessage {
          failures.append("\(comp.platform.displayName): \(msg)")
        }
      } catch {
        failures.append("\(comp.platform.displayName): \(error.localizedDescription)")
      }
    }

    reloadAll()
    if failures.isEmpty {
      showOverlay("Published \(successCount) post\(successCount == 1 ? "" : "s")", symbol: "checkmark.seal.fill")
    } else {
      showOverlay("Published \(successCount); \(failures.count) need action", symbol: "exclamationmark.triangle", isError: true)
    }
  }

  // MARK: - Media Import

  func importMediaFile() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.image, .movie, .audio]
    NSApp.activate()
    guard panel.runModal() == .OK else { return }
    var count = 0
    for url in panel.urls {
      do {
        let stored = try ManagedMediaStore.importFile(from: url)
        let ext = url.pathExtension.lowercased()
        let kind: MediaAssetKind = ["mp4", "mov", "m4v", "webm"].contains(ext) ? .video
          : (["wav", "mp3", "m4a", "aac", "flac"].contains(ext) ? .audio : .image)
        let mime = kind == .video ? "video/mp4" : (kind == .audio ? "audio/wav" : "image/png")
        let asset = MediaAsset(
          draftID: activeDraft?.id,
          runID: activeRun?.id,
          kind: kind,
          title: url.lastPathComponent,
          relativeFilePath: stored.relativePath,
          mimeType: mime,
          source: .imported,
          fileSizeBytes: stored.fileSize
        )
        context.insert(asset)
        count += 1
      } catch {
        showOverlay("Import failed: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      }
    }
    try? context.save()
    reloadAll()
    if count > 0 {
      showOverlay("Imported \(count) media file\(count == 1 ? "" : "s") into library", symbol: "photo.badge.plus")
    }
  }

  // MARK: - Analytics & Insights

  func refreshAllPublishedAnalytics(manual: Bool = true) async {
    showOverlay("Refreshing analytics snapshots…", symbol: "arrow.clockwise", isWorking: true)
    let count = await performanceService.refreshDuePosts(posts: publishedPosts, accounts: accounts, manual: manual)
    reloadAll()
    showOverlay("Refreshed \(count) post\(count == 1 ? "" : "s")", symbol: "checkmark.circle")
  }

  func runInsightQuery(
    question: String,
    platformFilter: PublishingPlatform?,
    daysWindow: Int,
    modelMode: InsightModelMode
  ) async -> InsightReport {
    showOverlay("Analyzing comparable posts…", symbol: "sparkles", isWorking: true)
    let ws = workspace
    let cloudGenerator: (@Sendable (String) async throws -> String)?
    if modelMode == .cloud {
      cloudGenerator = { @Sendable prompt in
        try await Self.runTextGeneration(workspace: ws, prompt: prompt, modelRef: nil).text
      }
    } else {
      cloudGenerator = nil
    }
    let report = await insightsService.analyze(
      question: question,
      posts: publishedPosts,
      workflows: workflows,
      platformFilter: platformFilter,
      daysWindow: daysWindow,
      modelMode: modelMode,
      modelName: modelMode == .local ? "Local on Mac" : "Cloud Model",
      cloudSummaryGenerator: cloudGenerator
    )
    reloadAll()
    showOverlay("Insight report ready (\(report.comparablePostCount) comparable posts)", symbol: "sparkles")
    return report
  }

  // MARK: - Provider bridge

  private static func runTextGeneration(
    workspace: Workspace,
    prompt: String,
    modelRef: ModelRef?
  ) async throws -> (text: String, modelID: String?, costUSD: Double?) {
    let providers = workspace.providers
    let preferred = modelRef ?? workspace.preferences.lastModel(.rewrite)
    guard let resolved = preferred, providers.isAvailable(resolved) else {
      return ("", nil, nil)
    }
    let messages = [ChatMessage(role: "user", content: prompt)]
    if resolved.isLocal {
      let text = try await LocalLLM.shared.streamChat(model: resolved.modelID, messages: messages, onLoading: {}, onDelta: { _ in })
      return (text, resolved.modelID, 0)
    }
    if providers.isFlowcy(resolved) {
      let text = try await providers.flowcy.streamChat(modelID: resolved.modelID, messages: messages, onDelta: { _ in })
      return (text, resolved.modelID, nil)
    }
    if let client = try? providers.client(for: resolved) {
      let text = try await client.streamChat(model: resolved.modelID, messages: messages, onUsage: { _ in }, onDelta: { _ in })
      return (text, resolved.modelID, nil)
    }
    return ("", nil, nil)
  }

  private static func runImageGeneration(
    workspace: Workspace,
    prompt: String,
    aspectRatio: String,
    modelRef: ModelRef?
  ) async throws -> Data? {
    let providers = workspace.providers
    let preferred = modelRef ?? workspace.preferences.lastModel(.image)
    guard let resolved = preferred, providers.isAvailable(resolved), let client = try? providers.client(for: resolved) else {
      return nil
    }
    let size: ImageSize = aspectRatio == "9:16" || aspectRatio == "4:5" ? .portrait : (aspectRatio == "1:1" ? .square : .landscape)
    return try await client.generateImage(model: resolved.modelID, prompt: prompt, size: size.value(for: resolved.modelID))
  }
}

struct ActionStatusOverlay: Identifiable, Equatable {
  let id = UUID()
  let message: String
  let symbol: String
  let isWorking: Bool
  let isError: Bool
}
