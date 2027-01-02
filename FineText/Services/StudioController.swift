import AppKit
import Foundation
import SwiftData

extension Workspace {
  func rewritePresets(for platform: PublishingPlatform?, presetID: String?, custom: CustomPlatform? = nil) -> RewritePresets {
    if let custom { return RewritePresets(custom: custom, presetID: presetID) }
    return RewritePresets(platform: platform, presetID: presetID, catalog: presets.catalog,
                   bundled: presets.bundledEntries, preferredTone: { preferences.tone(for: $0) })
  }
}

/// Central `@Observable` controller for FineText's full desktop workspace.
/// Separates draft/flow/publishing/insights state from the compact menu bar `Workspace`.
@MainActor @Observable final class StudioController {
  let context: ModelContext
  let workspace: Workspace
  var preferences: Preferences { workspace.preferences }
  let autosave: DraftAutosave
  private(set) var storageHealth: StorageHealth
  let filmStudio: FilmStudioClient
  let workflowEngine: WorkflowExecutionEngine
  private let liveExecutor: LiveWorkflowStepExecutor
  /// Web search for the assistant's reference lookups.
  let evidence: EvidenceClient
  /// Passages selected in the editor, waiting in the assistant window.
  var agentQueue: [DraftEditRequest] = []
  var draftMediaJobs: [DraftMediaJob] = []
  var researchSessions: [DraftResearchSession] = []
  var draftResearchJobs: [DraftResearchJob] { researchSessions.map(\.job) }
  let publishingService: PublishingService
  let performanceService: PerformanceTrackingService
  let insights = InsightDashboardStore()
  /// Text for the agent's composer, handed over by another page.
  var agentPrompt: String?
  let postReports = PostReportStore()

  private var selections = StudioDraftSelections()
  var selectedDestination: StudioDestination = .insights {
    didSet {
      switch selectedDestination {
      case .drafts:
        selections.editor = .drafts
        selections.drafts.workflowID = activeDraft?.selectedWorkflowID
      case .flows:
        selections.editor = .flows
      default:
        break
      }
    }
  }

  var activeDraft: ContentDraft? {
    let id = selections.active.draftID
    return drafts.first { $0.id == id }
  }

  var activeRun: WorkflowRun? {
    guard let draft = activeDraft, let id = draft.latestRunID else { return nil }
    // The latest run may be on another device. Runs don't sync, so show the latest one here.
    return runs.first { $0.id == id && $0.draftID == draft.id } ?? runs.first { $0.draftID == draft.id }
  }

  private(set) var executingRun: WorkflowRun?
  private var flowTask: Task<Void, Never>?
  var isExecutingFlow: Bool { executingRun != nil }
  private(set) var isStoppingFlow = false
  var selectedWorkflowID: UUID? {
    get { selections.active.workflowID }
    set { selections.active.workflowID = newValue }
  }
  var selectedStepID: UUID?
  var selectedCompositionPlatform: PublishingPlatform = .x
  var selectedPublishedPostID: UUID?

  // Overlay status feedback (required by UI design guidelines for all CUD/action updates)
  var rerunRequest: WorkflowRerunRequest?
  var actionOverlay: ActionStatusOverlay?
  var filmStudioFailure: (step: String, error: FilmStudioError)?
  var showStorageRecoveryError: String?

  // Cached queries refreshed on mutation
  private(set) var drafts: [ContentDraft] = []
  private(set) var draftFolders: [DraftFolder] = []
  private(set) var workflows: [Workflow] = []
  private(set) var runs: [WorkflowRun] = []
  private(set) var mediaAssets: [MediaAsset] = []
  private(set) var compositions: [PlatformComposition] = []
  private(set) var accounts: [PublishingAccount] = []
  private(set) var attempts: [PublicationAttempt] = []
  private(set) var publishedPosts: [PublishedPost] = []
  private(set) var researchReferences: [ResearchReference] = []

  init(
    container: ModelContainer,
    storageHealth: StorageHealth,
    workspace: Workspace,
    filmStudio: FilmStudioClient? = nil
  ) {
    let context = container.mainContext
    self.context = context
    autosave = DraftAutosave { try context.save() }
    self.storageHealth = storageHealth
    self.workspace = workspace
    let filmStudio = filmStudio ?? FilmStudioClient(transport: LiveFilmStudioTransport(token: {
      try await workspace.providers.flowcy.accessToken(forceRefresh: false)
    }))
    self.filmStudio = filmStudio

    let evidence = EvidenceClient.flowcy(
      isSignedIn: { workspace.providers.flowcy.isSignedIn },
      postSearch: { body in try await workspace.providers.flowcy.webSearch(body: body) }
    )
    self.evidence = evidence
    let liveExecutor = LiveWorkflowStepExecutor(
      filmStudio: filmStudio,
      evidence: evidence,
      rewritePresets: { step in
        workspace.rewritePresets(for: step.branchPlatform, presetID: step.presetID)
      },
      narrativeModels: { [weak workspace] in
        guard let store = workspace?.providers else { return [] }
        let sources = [ProviderStore.flowcyProvider] + store.textAgents + store.providers
        var seen = Set<ModelRef>()
        return (sources.map(\.id) + [Provider.localID]).flatMap { id in
          store.models(for: id, kind: .text).compactMap { model -> NarrativeModel? in
            let ref = ModelRef(providerID: id, modelID: model.id)
            guard store.isAvailable(ref), seen.insert(ref).inserted else { return nil }
            return NarrativeModel(ref: ref, name: store.displayName(ref))
          }
        }
      },
      textGenerator: { [weak workspace] prompt, modelRef in
        guard let workspace else { return ("", nil, nil) }
        return try await Self.runTextGeneration(workspace: workspace, prompt: prompt, modelRef: modelRef)
      },
      motionDesigner: { [weak workspace] session, turn, modelRef in
        guard let workspace else { return nil }
        return try await MotionDesignAgent.run(turn, session: session, workspace: workspace, modelRef: modelRef)
      },
      imageGenerator: { [weak workspace] prompt, aspectRatio, modelRef in
        guard let workspace else { return nil }
        return try await Self.runImageGeneration(workspace: workspace, prompt: prompt, aspectRatio: aspectRatio, modelRef: modelRef)
      },
      emailSender: { input in
        try await Self.runEmailSend(input: input, container: container)
      }
    )

    self.liveExecutor = liveExecutor
    self.workflowEngine = WorkflowExecutionEngine(context: container.mainContext, executor: liveExecutor)
    self.publishingService = PublishingService(context: container.mainContext)
    self.performanceService = PerformanceTrackingService(context: container.mainContext)

    reloadAll()

    workflowEngine.refineMedia = { [weak self] step, asset, instructions, input in
      guard let self else { throw CancellationError() }
      let changes = [step.instructions, instructions].filter { !$0.isEmpty }.joined(separator: "\n")
      if asset.kind == .image {
        let data = try Data(contentsOf: asset.localURL())
        guard let image = try await Self.runImageGeneration(workspace: self.workspace, prompt: changes,
          aspectRatio: step.aspectRatio ?? "16:9", modelRef: step.modelRef, input: data) else { throw APIError.empty }
        let payload = GeneratedMediaPayload(kind: .image, title: step.title, sourceURL: nil, rawData: image,
          fileExtension: "png", mimeType: "image/png", source: .fineTextImage, durationSeconds: nil,
          filmStudioDocumentID: nil, filmStudioAssetID: nil)
        return StepExecutionOutput(text: input.upstreamText, mediaAssets: [payload])
      }
      guard let model = step.modelRef ?? self.preferences.agent(for: .flowStep) else {
        throw WorkflowEngineError.modelUnavailable("Video refinement")
      }
      let revised = try await self.refineMotion(asset, instructions: changes, model: model)
      guard let payload = revised.generated, let data = payload.rawData else { throw APIError.empty }
      let live = try JSONDecoder().decode(LiveMotion.self, from: data)
      let item = MediaAsset(kind: .video, title: step.title, relativeFilePath: "", mimeType: payload.mimeType,
        source: .filmStudio, filmStudioDocumentID: payload.filmStudioDocumentID, filmStudioAssetID: payload.filmStudioAssetID)
      let rendered = try await live.render(item, with: self.filmStudio)
      var output = LiveWorkflowStepExecutor.mapFilmResponse(rendered, kind: .video, title: step.title, text: input.upstreamText)
      if !output.mediaAssets.isEmpty, step.exportsVideoCaptions {
        output.mediaAssets[0].captions = try? String(contentsOf: asset.captionURL(), encoding: .utf8)
      }
      return output
    }
    workflowEngine.onStepFinished = { step, run in
      GenerationNotifier.shared.send(.init(step: step, in: run))
    }
    autosave.onFailure = { [weak self] error in
      self?.showOverlay("Couldn’t save draft: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
    }
    for name in [NSApplication.didResignActiveNotification, NSApplication.willTerminateNotification] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [autosave] _ in
        MainActor.assumeIsolated { autosave.flush() }
      }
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
    draftFolders = DraftGrouping.sortedFolders((try? context.fetch(FetchDescriptor<DraftFolder>())) ?? [])
    selections.reconcile(with: drafts)
    workflows = (try? context.fetch(FetchDescriptor<Workflow>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
    runs = (try? context.fetch(FetchDescriptor<WorkflowRun>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
    mediaAssets = (try? context.fetch(FetchDescriptor<MediaAsset>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
    compositions = (try? context.fetch(FetchDescriptor<PlatformComposition>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
    accounts = (try? StudioPersistence.accounts(in: context, session: .current)) ?? []
    attempts = (try? context.fetch(FetchDescriptor<PublicationAttempt>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
    publishedPosts = (try? StudioPersistence.posts(in: context, session: .current)) ?? []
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
    guard FineTextSession.current == .normal else { return }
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

  func selectDraft(_ draft: ContentDraft) {
    selections.selectDraft(draft)
  }

  func selectFlowDraft(_ draft: ContentDraft) {
    selections.selectFlowDraft(draft)
  }

  func selectComposerDraft(_ draft: ContentDraft) {
    selections.selectComposerDraft(draft)
  }

  func selectAgentDraft(_ draft: ContentDraft) {
    selections.active.draftID = draft.id
  }

  func openFlow(for draft: ContentDraft, workflowID: UUID?) {
    selections.flows = .init(draftID: draft.id, workflowID: workflowID)
    selectedDestination = .flows
  }

  func editDraft(_ draft: ContentDraft) {
    selectDraft(draft)
    selectedDestination = .drafts
  }

  /// Opens the flow or draft a notification is about.
  func openGeneration(_ id: UUID, draftID: UUID) {
    guard let draft = drafts.first(where: { $0.id == draftID }) else { return }
    if let run = runs.first(where: { $0.id == id }) {
      openFlow(for: draft, workflowID: run.workflowID)
    } else {
      editDraft(draft)
    }
  }

  func folder(for draft: ContentDraft) -> DraftFolder? {
    guard let id = draft.folderID else { return nil }
    return draftFolders.first { $0.id == id }
  }

  func createNewDraft(from session: RefinementSession? = nil, folderID: UUID? = nil) {
    let wf = selectedWorkflow
    let targetFolder = folderID.flatMap { id in draftFolders.first { $0.id == id } }
    let draft = ContentDraft(
      title: session?.title ?? "",
      originalText: session?.originalText ?? "",
      workflowID: wf?.id,
      enabledPlatforms: wf?.targetPlatforms ?? [.x, .linkedin, .youtube],
      folderID: targetFolder?.id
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
    selections.reconcile(with: drafts)
    editDraft(draft)
    let message: String = if session != nil {
      "Created a draft from Menu Bar History"
    } else if let targetFolder {
      "Created a draft in “\(targetFolder.displayName)”"
    } else {
      "Created a draft"
    }
    showOverlay(message, symbol: "doc.on.doc")
  }

  // MARK: - Draft Folder CRUD

  @discardableResult
  func createDraftFolder(name: String) -> DraftFolder? {
    let trimmed = DraftFolder.normalizedName(name)
    guard !trimmed.isEmpty else { return nil }
    let folder = DraftFolder(name: trimmed)
    context.insert(folder)
    do {
      try context.save()
    } catch {
      context.delete(folder)
      showOverlay("Couldn’t create folder: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return nil
    }
    draftFolders = DraftGrouping.sortedFolders(draftFolders + [folder])
    showOverlay("Created folder “\(folder.displayName)”", symbol: "folder.badge.plus")
    return folder
  }

  @discardableResult
  func renameDraftFolder(_ folder: DraftFolder, to name: String) -> Bool {
    let trimmed = DraftFolder.normalizedName(name)
    guard !trimmed.isEmpty else { return false }
    let previousName = folder.name
    let previousUpdatedAt = folder.updatedAt
    folder.name = trimmed
    folder.updatedAt = .now
    do {
      try context.save()
    } catch {
      folder.name = previousName
      folder.updatedAt = previousUpdatedAt
      showOverlay("Couldn’t rename folder: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return false
    }
    draftFolders = DraftGrouping.sortedFolders(draftFolders)
    showOverlay("Renamed folder to “\(folder.displayName)”", symbol: "folder")
    return true
  }

  func deleteDraftFolder(_ folder: DraftFolder) {
    let id = folder.id
    let name = folder.displayName
    let allDrafts = (try? context.fetch(FetchDescriptor<ContentDraft>())) ?? drafts
    let affected = allDrafts.filter { $0.folderID == id }
    for draft in affected { draft.folderID = nil }
    context.delete(folder)
    do {
      try context.save()
    } catch {
      for draft in affected { draft.folderID = id }
      context.rollback()
      showOverlay("Couldn’t delete folder: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return
    }
    reloadAll()
    showOverlay("Deleted folder “\(name)”", symbol: "trash")
  }

  @discardableResult
  func moveDraft(_ draft: ContentDraft, to folder: DraftFolder?) -> Bool {
    moveDrafts(withIDs: [draft.id], to: folder)
  }

  @discardableResult
  func moveDrafts(withIDs ids: [UUID], to folder: DraftFolder?) -> Bool {
    let targetID = folder?.id
    let matching = ids.compactMap { id in drafts.first { $0.id == id } }
    let toMove = matching.filter { $0.folderID != targetID }
    guard !toMove.isEmpty else { return false }
    let previous = toMove.map { ($0, $0.folderID) }
    for draft in toMove { draft.folderID = targetID }
    do {
      try autosave.save()
    } catch {
      for (draft, oldFolderID) in previous { draft.folderID = oldFolderID }
      showOverlay("Couldn’t move draft: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return false
    }
    if let folder {
      let message = toMove.count == 1 ? "Moved to “\(folder.displayName)”" : "Moved \(toMove.count) drafts to “\(folder.displayName)”"
      showOverlay(message, symbol: "folder")
    } else {
      let message = toMove.count == 1 ? "Removed from folder" : "Removed \(toMove.count) drafts from folder"
      showOverlay(message, symbol: "folder.badge.minus")
    }
    return true
  }

  /// Every edit saves itself shortly after the last change.
  func draftEdited(_ draft: ContentDraft) {
    moveToFront(draft)
    autosave.schedule()
  }

  /// Keep the cached draft list in edit order without refetching the store on every keystroke.
  private func moveToFront(_ draft: ContentDraft) {
    draft.updatedAt = .now
    guard drafts.first?.id != draft.id, let index = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
    drafts.remove(at: index)
    drafts.insert(draft, at: 0)
  }

  /// Saves an action's result right away and confirms it. Typing and toggles use `draftEdited`.
  func saveDraft(_ draft: ContentDraft, successMessage: String) {
    commitDraft(draft, message: successMessage, symbol: "checkmark.circle")
  }

  func deleteDraft(_ draft: ContentDraft) {
    let imageDirectory = draft.imageDirectory
    let id = draft.id
    draft.deleteVersions(in: context)
    draft.deleteStoredImages(in: context)
    context.delete(draft)
    do {
      try context.save()
    } catch {
      showOverlay("Couldn’t delete draft: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return
    }
    try? FileManager.default.removeItem(at: imageDirectory)
    agentQueue.removeAll { $0.draftID == id }
    for job in draftMediaJobs where job.draftID == id { job.task?.cancel() }
    draftMediaJobs.removeAll { $0.draftID == id }
    for session in researchSessions where session.job.draftID == id {
      session.job.stop("Draft deleted")
      session.agent.stop()
    }
    researchSessions.removeAll { $0.job.draftID == id }
    reloadAll()
    showOverlay("Draft deleted", symbol: "trash")
  }

  // MARK: - Draft versions & references

  /// Saves new content as a version and reports it. Nil means nothing changed or the save failed.
  @discardableResult
  func reviseDraft(_ draft: ContentDraft, title: String? = nil, text: String, source: DraftChangeSource,
                   note: String = "", message: String) -> DraftVersion? {
    guard let version = draft.revise(title: title, text: text, source: source, note: note, in: context) else { return nil }
    return commitDraft(draft, message: message, symbol: source.symbolName) ? version : nil
  }

  func restoreVersion(_ version: DraftVersion, of draft: ContentDraft) {
    reviseDraft(draft, title: version.title, text: version.text, source: .restore,
                note: "From version \(version.number)", message: "Restored version \(version.number)")
  }

  /// Brings back the text from before an assistant change, along with the references it added.
  func undoChange(_ change: DraftChange) {
    guard let draft = drafts.first(where: { $0.id == change.draftID }) else { return }
    draft.revise(text: change.before, source: .restore, note: "Undid an assistant change", in: context)
    let added = Set(change.references.map(\.id))
    draft.references.removeAll { added.contains($0.id) }
    commitDraft(draft, message: "Undid the change", symbol: "arrow.uturn.backward")
  }

  @discardableResult
  func saveReference(_ reference: DraftReference, in draft: ContentDraft) -> DraftReference {
    let updating = draft.references.contains { $0.id == reference.id }
    let saved = draft.saveReference(reference)
    commitDraft(draft, message: updating ? "Updated reference" : "Added reference", symbol: "quote.opening")
    return saved
  }

  func removeReference(_ reference: DraftReference, from draft: ContentDraft) {
    draft.removeReference(reference.id)
    commitDraft(draft, message: "Removed reference", symbol: "trash")
  }

  @discardableResult
  private func commitDraft(_ draft: ContentDraft, message: String, symbol: String) -> Bool {
    moveToFront(draft)
    do {
      try autosave.save()
      showOverlay(message, symbol: symbol)
      return true
    } catch {
      showOverlay("Couldn’t save draft: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return false
    }
  }

  /// What a run's Update Draft steps changed, for the conversation that started it.
  func draftChanges(from run: WorkflowRun) -> [DraftChange] {
    drafts.compactMap { draft in
      let versions = draft.versions(in: context)
      guard let last = versions.first(where: { $0.runID == run.id }),
            let first = versions.last(where: { $0.runID == run.id }) else { return nil }
      let before = versions.first { $0.number < first.number }?.text ?? ""
      return DraftChange(draftID: draft.id, draftTitle: draft.displayTitle, note: last.note, before: before,
                         after: last.text, version: last.number)
    }
  }

  func queueAgentEdit(_ request: DraftEditRequest) {
    agentQueue.append(request)
    showOverlay("Added to the assistant", symbol: "sparkles")
  }

  // MARK: - Workflow CRUD & Versioning

  @discardableResult
  func createWorkflow(name: String, summary: String, platforms: [PublishingPlatform], customChoices: [(CustomPlatform, String)] = [], translateBeforeSplit: Bool, languageCode: String?) -> Workflow {
    let wf = Workflow(name: name.trimmed.isEmpty ? "Untitled Flow" : name.trimmed, summary: summary.trimmed)
    var steps: [WorkflowStepDefinition] = [
      WorkflowStepDefinition(kind: .originalText, title: "Original text", orderIndex: 0)
    ]
    var sharedIdx = 1
    if translateBeforeSplit, let lang = languageCode, !lang.isEmpty {
      steps.append(WorkflowStepDefinition(kind: .translate, title: "Translate → \(Language.named(code: lang).name)", orderIndex: sharedIdx, targetLanguageCode: lang))
      sharedIdx += 1
    }
    var resolvedPlatforms = platforms.filter { $0 != .custom }
    if !customChoices.isEmpty { resolvedPlatforms.append(.custom) }
    if resolvedPlatforms.isEmpty { resolvedPlatforms = [.x, .linkedin] }
    steps.append(WorkflowStepDefinition(kind: .splitByPlatform, title: "Split by platform", orderIndex: sharedIdx, splitPlatforms: resolvedPlatforms))
    for platform in resolvedPlatforms where platform != .custom {
      var order = 0
      steps.append(WorkflowStepDefinition(kind: .rewrite, title: "Rewrite", branchPlatform: platform, orderIndex: order, instructions: "Adapt for \(platform.displayName).", presetID: platform.defaultPresetID))
      order += 1
      if !translateBeforeSplit, let lang = languageCode, !lang.isEmpty {
        steps.append(WorkflowStepDefinition(kind: .translate, title: "Translate → \(Language.named(code: lang).name)", branchPlatform: platform, orderIndex: order, targetLanguageCode: lang))
      }
    }
    for (index, selection) in customChoices.enumerated() {
      var rewrite = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .custom, orderIndex: 2 * index, presetID: selection.1)
      rewrite.customPlatform = selection.0
      steps.append(rewrite)
      if !translateBeforeSplit, let lang = languageCode, !lang.isEmpty {
        steps.append(WorkflowStepDefinition(kind: .translate, title: "Translate → \(Language.named(code: lang).name)",
                                           branchPlatform: .custom, orderIndex: 2 * index + 1, targetLanguageCode: lang))
      }
    }
    let version = WorkflowVersion(workflowID: wf.id, versionNumber: 1, changeNote: "Created flow", steps: WorkflowGraphBuilder.addingComposePosts(to: steps, for: [.flowcyBlog]))
    wf.versions.append(version)
    context.insert(wf)
    try? context.save()
    reloadAll()
    selectedWorkflowID = wf.id
    showOverlay("Created flow “\(wf.name)”", symbol: "arrow.triangle.branch")
    return wf
  }

  @discardableResult
  func saveNewVersion(of workflow: Workflow, steps: [WorkflowStepDefinition], changeNote: String) -> WorkflowVersion? {
    let previousPlatforms = workflow.targetPlatforms
    let nextNum = workflow.currentVersionNumber + 1
    let version = WorkflowVersion(
      workflowID: workflow.id,
      versionNumber: nextNum,
      changeNote: changeNote.trimmed.isEmpty ? "Updated steps" : changeNote.trimmed,
      steps: steps
    )
    do {
      try context.save()
      try context.transaction {
        workflow.versions.append(version)
        workflow.currentVersionNumber = nextNum
        let removed = Set(previousPlatforms).subtracting(version.targetPlatforms)
        if !removed.isEmpty {
          for draft in drafts where draft.selectedWorkflowID == workflow.id && !draft.isArchived {
            draft.removeFlowPlatforms(removed)
          }
        }
        if let draft = activeDraft, draft.selectedWorkflowID == workflow.id {
          draft.enabledPlatforms += version.targetPlatforms.filter { !previousPlatforms.contains($0) }
        }
        workflow.updatedAt = .now
      }
    } catch {
      showOverlay("Couldn’t save flow: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return nil
    }
    reloadAll()
    showOverlay("Saved \(workflow.name) v\(nextNum)", symbol: "checkmark.circle")
    return version
  }

  func duplicateWorkflow(_ source: Workflow, named name: String, steps: [WorkflowStepDefinition]) -> Bool {
    let copy: Workflow
    do {
      copy = try source.duplicate(named: name, steps: steps)
      try context.save()
      try context.transaction { context.insert(copy) }
    } catch {
      showOverlay("Couldn’t duplicate flow: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return false
    }
    reloadAll()
    selectedWorkflowID = copy.id
    showOverlay("Created “\(copy.name)”", symbol: "plus.square.on.square")
    return true
  }

  func restoreVersion(_ version: WorkflowVersion, in workflow: Workflow) {
    _ = saveNewVersion(of: workflow, steps: version.steps, changeNote: "Restored from v\(version.versionNumber)")
  }

  func deleteWorkflow(_ workflow: Workflow) {
    // Soft-delete preserves historical drafts, runs, and published posts.
    do {
      try context.save()
      try context.transaction {
        workflow.isDeleted = true
        workflow.updatedAt = .now
      }
    } catch {
      showOverlay("Couldn’t delete flow: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return
    }
    reloadAll()
    if selections.flows.workflowID == workflow.id { selections.flows.workflowID = activeWorkflows.first?.id }
    if selections.composer.workflowID == workflow.id { selections.composer.workflowID = activeWorkflows.first?.id }
    if selections.drafts.workflowID == workflow.id { selections.drafts.workflowID = activeWorkflows.first?.id }
    showOverlay("Removed “\(workflow.name)” from library", symbol: "trash")
  }

  // MARK: - Running Flows

  func runFlowForActiveDraft() async {
    guard !isExecutingFlow else { return }
    guard let draft = activeDraft else { return }
    guard let wf = selectedWorkflow, let baseSteps = wf.currentVersion?.steps, !baseSteps.isEmpty else {
      showOverlay("Choose a flow with steps before running", symbol: "arrow.triangle.branch", isError: true)
      return
    }

    guard storageHealth.isPersistent else {
      showOverlay("Paid generation is paused in a temporary session. Recover storage or export your draft.", symbol: "exclamationmark.triangle", isError: true)
      return
    }

    showOverlay("Running \(wf.name)…", symbol: "play.circle", isWorking: true)
    do {
      let run = try workflowEngine.createRun(for: draft, workflow: wf, baseSteps: baseSteps)
      runs.insert(run, at: 0)
      openFlow(for: draft, workflowID: wf.id)
      await executeFlow(run, draft: draft)
    } catch {
      showOverlay(error.localizedDescription, symbol: "xmark.octagon", isError: true)
    }
  }

  func resumeRun(_ run: WorkflowRun, scope: WorkflowExecutionScope = .resume) async {
    guard !isExecutingFlow else { return }
    guard let draft = drafts.first(where: { $0.id == run.draftID }) else { return }
    if scope != .resume && !storageHealth.isPersistent {
      showOverlay(WorkflowEngineError.temporaryStorageBlocksExternalOperation.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
      return
    }
    do {
      switch scope {
      case .resume, .failedOnly, .replace, .keep:
        let workflow = workflows.first { $0.id == run.workflowID }
        try workflowEngine.applyLatestSettings(to: run, draft: draft, workflow: workflow)
      case .incomplete:
        guard activeRun?.id == run.id, activeDraft?.id == draft.id, let workflow = selectedWorkflow else { return }
        try workflowEngine.extendRun(run, draft: draft, workflow: workflow)
      case .step:
        break
      }
    } catch {
      showOverlay(error.localizedDescription, symbol: "xmark.octagon", isError: true)
      return
    }
    let message: String = switch scope {
    case .keep: "Keeping the saved output…"
    case .replace(_, let refinement): refinement == nil ? "Regenerating…" : "Refining with Agent…"
    case .resume: "Resuming \(run.workflowName)…"
    case .incomplete: "Running incomplete steps…"
    case .failedOnly: "Retrying failed steps…"
    case .step(let id): "Rerunning \(run.frozenSteps.first { $0.id == id }?.displayLabel ?? "step")…"
    }
    showOverlay(message, symbol: "play.circle", isWorking: true)
    await executeFlow(run, draft: draft, scope: scope)
  }

  /// Bring the saved flow's edited settings into this run, then rerun from the edited step.
  func rerunWithEdits(_ run: WorkflowRun, from stepID: UUID) async {
    guard !isExecutingFlow, activeRun?.id == run.id, let workflow = selectedWorkflow,
          let draft = drafts.first(where: { $0.id == run.draftID }) else { return }
    do {
      guard storageHealth.isPersistent else { throw WorkflowEngineError.temporaryStorageBlocksExternalOperation }
      try workflowEngine.extendRun(run, draft: draft, workflow: workflow, allowingEdits: true)
    } catch {
      showOverlay(error.localizedDescription, symbol: "xmark.octagon", isError: true)
      return
    }
    // An edited earlier step has to finish first. Resume reaches this step in order.
    await resumeRun(run, scope: run.canRerunStep(stepID) ? .step(stepID) : .resume)
  }

  func revealFilmStudioProject(_ filmID: String) {
    guard let package = FilmStudioClient.savedProject(filmID) else {
      showOverlay(FilmStudioError.filmUnavailable(filmID).localizedDescription, symbol: "exclamationmark.triangle", isError: true)
      return
    }
    NSWorkspace.shared.activateFileViewerSelecting([package])
  }

  private func executeFlow(_ run: WorkflowRun, draft: ContentDraft, scope: WorkflowExecutionScope = .resume) async {
    executingRun = run
    defer {
      flowTask = nil
      executingRun = nil
      isStoppingFlow = false
    }
    let task = Task { await performFlow(run, draft: draft, scope: scope) }
    flowTask = task
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func performFlow(_ run: WorkflowRun, draft: ContentDraft, scope: WorkflowExecutionScope) async {
    let progressID = actionOverlay?.id
    GenerationNotifier.shared.prepare()
    var failure: (step: String, error: FilmStudioError)?
    do {
      _ = try await workflowEngine.execute(
        run: run,
        originalText: run.sourceText(for: draft),
        draftTitle: draft.title,
        storageHealth: storageHealth,
        scope: scope
      ) { step, error in
        guard failure == nil else { return }
        let prefix = step.branchPlatform.map { $0.displayName + " · " } ?? ""
        failure = (prefix + step.title, error)
      }
      reloadAll()
      if let conflict = workflowEngine.outputConflict,
         let step = run.frozenSteps.first(where: { $0.id == conflict.stepID }) {
        clearOverlay()
        selectedStepID = step.id
        rerunRequest = WorkflowRerunRequest(run: run, step: step, conflict: conflict)
        return
      }
      if run.status == .stopped {
        showOverlay("Flow stopped. Submitted external jobs may continue.", symbol: "stop.circle")
        return
      }
      GenerationNotifier.shared.send(.init(flow: run))
      // A different draft or run may have been opened while this one was executing.
      guard activeRun?.id == run.id else {
        if actionOverlay?.id == progressID { clearOverlay() }
        return
      }
      if let failure {
        if actionOverlay?.id == progressID { clearOverlay() }
        filmStudioFailure = failure
        return
      }
      let failed = run.currentResults.contains { $0.state == .failed }
      showOverlay("\(run.status.displayName) · \(run.completedStepCount) of \(run.totalActiveStepCount) complete\(run.postsNotice)",
                  symbol: failed ? "exclamationmark.triangle" : "checkmark.circle", isError: failed)
    } catch {
      if !Task.isCancelled { GenerationNotifier.shared.send(.init(flow: run, error: error)) }
      showOverlay(error.localizedDescription, symbol: "xmark.octagon", isError: true)
    }
  }

  func checkFilmStudioConnection(for step: String) async {
    showOverlay("Checking Film Studio CLI…", symbol: "network", isWorking: true)
    let progressID = actionOverlay?.id
    do {
      try await filmStudio.checkConnection()
      guard actionOverlay?.id == progressID else { return }
      showOverlay("Film Studio CLI is ready. Resume the flow from Drafts.", symbol: "checkmark.circle")
    } catch let error as FilmStudioError {
      guard actionOverlay?.id == progressID else { return }
      clearOverlay()
      filmStudioFailure = (step, error)
    } catch {
      showOverlay(error.localizedDescription, symbol: "xmark.octagon", isError: true)
    }
  }

  func pauseActiveRun() {
    guard isExecutingFlow, !isStoppingFlow else { return }
    workflowEngine.isPaused = true
    showOverlay("Pausing when running steps finish…", symbol: "pause.circle")
  }

  func stopFlow() {
    guard let flowTask, !isStoppingFlow else { return }
    isStoppingFlow = true
    flowTask.cancel()
    showOverlay("Stopping flow…", symbol: "stop.circle", isWorking: true)
  }

  // MARK: - Composer & Publishing

  func compositions(for runID: UUID?) -> [PlatformComposition] {
    guard let draft = activeDraft else { return [] }
    let order = Dictionary(uniqueKeysWithValues: PublishingPlatform.allCases.enumerated().map { ($1, $0) })
    return compositions
      .filter { $0.draftID == draft.id && $0.runID == runID }
      .sorted {
        if $0.platform == $1.platform { return $0.destinationName.localizedStandardCompare($1.destinationName) == .orderedAscending }
        return (order[$0.platform] ?? 99) < (order[$1.platform] ?? 99)
      }
  }

  /// In the order chosen for the post, which is also the carousel order.
  func attachedMedia(for composition: PlatformComposition) -> [MediaAsset] {
    composition.mediaAssetIDs.compactMap { id in mediaAssets.first { $0.id == id } }
  }

  /// The steps behind a post and what they produced. Nil for posts made without a flow.
  func postSources(for composition: PlatformComposition) -> (plan: PostPlan, outputs: RunOutputs)? {
    guard let run = runs.first(where: { $0.id == composition.runID }) else { return nil }
    let outputs = RunOutputs(run)
    return WorkflowGraphBuilder.postPlan(platform: composition.platform, postID: composition.rewriteStepID, in: outputs.steps)
      .map { ($0, outputs) }
  }

  func rewriteWordLimit(for composition: PlatformComposition) -> Int? {
    if let limit = composition.manualWordLimit { return limit }
    guard let run = runs.first(where: { $0.id == composition.runID }) else { return nil }
    return WorkflowGraphBuilder.source(of: composition.rewriteStepID, for: composition.platform, in: run.frozenSteps)?
      .rewrite?.wordLimit
  }

  func applyRewritePreset(to composition: PlatformComposition, presetID: String, tone: Tone?,
                          onAttempts: @escaping @MainActor (RewriteHistory) -> Void) async -> String? {
    showOverlay("Rewriting \(composition.destinationName) caption…", symbol: "wand.and.sparkles", isWorking: true)
    var step = WorkflowStepDefinition(kind: .rewrite, branchPlatform: composition.platform, toneRaw: tone?.rawValue,
                                      presetID: presetID, wordLimit: rewriteWordLimit(for: composition))
    step.customPlatform = composition.customPlatform
    let source = composition.caption
    let caption: String
    do {
      let output = try await liveExecutor.rewrite(step, source: source, original: source, allowFallback: false) { [weak self] history, status in
        onAttempts(history)
        self?.showOverlay(status, symbol: "wand.and.sparkles", isWorking: true)
      }
      guard output.state == .completed else {
        showOverlay(output.errorMessage ?? "Rewrite failed.", symbol: "exclamationmark.triangle", isError: true)
        return nil
      }
      caption = output.text
    } catch {
      showOverlay("Rewrite failed. \(error.localizedDescription)", symbol: "exclamationmark.triangle", isError: true)
      return nil
    }
    guard composition.modelContext != nil, composition.caption == source else {
      showOverlay("Caption changed during rewrite. Your edits were kept.", symbol: "info.circle")
      return nil
    }
    composition.prepareForEdit()
    composition.caption = caption
    composition.lastPresetID = presetID
    composition.rewriteTone = tone?.rawValue
    try? context.save()
    reloadAll()
    showOverlay("Updated \(composition.destinationName) caption (media unchanged)", symbol: "checkmark.circle")
    return caption
  }

  func publishSelected(_ selected: [(composition: PlatformComposition, accountID: UUID)]) async {
    guard storageHealth.isPersistent else {
      showOverlay(PublishingError.temporaryStorageBlocksPublishing.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
      return
    }
    showOverlay("Publishing \(selected.count) post\(selected.count == 1 ? "" : "s")…", symbol: "paperplane.fill", isWorking: true)
    var successCount = 0
    var processing = 0
    var failures: [String] = []
    let wfName = activeRun?.workflowName ?? selectedWorkflow?.name ?? "Custom Flow"
    let wfVersion = activeRun?.workflowVersionNumber ?? selectedWorkflow?.currentVersionNumber ?? 1

    for (comp, accountID) in selected {
      guard comp.accountID == accountID,
            let account = accounts.publishingAccount(for: comp.platform, id: accountID) else {
        failures.append("\(comp.destinationName): no connected account")
        continue
      }
      let attached = attachedMedia(for: comp)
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
        } else if attempt.state == .processing {
          processing += 1
        } else if let msg = attempt.errorMessage {
          failures.append("\(comp.destinationName): \(msg)")
        }
      } catch {
        failures.append("\(comp.destinationName): \(error.localizedDescription)")
      }
    }

    reloadAll()
    if failures.isEmpty && processing > 0 {
      showOverlay("Published \(successCount), processing \(processing)", symbol: "clock")
    } else if failures.isEmpty {
      showOverlay("Published \(successCount) post\(successCount == 1 ? "" : "s")", symbol: "checkmark.seal.fill")
    } else {
      showOverlay("Published \(successCount); \(failures.count) need action", symbol: "exclamationmark.triangle", isError: true)
    }
  }

  // MARK: - Media Import

  func keepImage(_ image: DraftLibraryImage, for draft: ContentDraft) throws {
    let asset = try image.save(for: draft.id, in: context, assets: mediaAssets)
    if !mediaAssets.contains(where: { $0.id == asset.id }) { mediaAssets.insert(asset, at: 0) }
  }

  func keepVideo(_ video: DraftLibraryVideo, for draft: ContentDraft) throws -> MediaAsset {
    if video.generated == nil, let existing = mediaAssets.first(where: { $0.kind.isVideoCompatible && $0.localURL() == video.url }) {
      return existing
    }
    let asset = try video.save(for: draft.id, in: context)
    if video.recordings.isEmpty { mediaAssets.insert(asset, at: 0) }
    else { reloadAll() }
    return asset
  }

  var mediaDraft: ContentDraft? {
    get { drafts.first { $0.id == selections.mediaDraftID } }
    set { selections.mediaDraftID = newValue?.id }
  }

  var libraryAssets: [MediaAsset] {
    guard let id = selections.mediaDraftID else { return mediaAssets }
    return mediaAssets.filter { $0.draftID == id }
  }

  func importMediaFile() {
    let draft = selectedDestination == .mediaLibrary ? mediaDraft : activeDraft
    let run = runs.first { $0.id == draft?.latestRunID && $0.draftID == draft?.id }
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
          draftID: draft?.id,
          runID: run?.id,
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

  private func playableAsset(_ asset: MediaAsset) async throws -> MediaAsset {
    guard asset.isLiveMotion else { return asset }
    let ids = try await workflowEngine.postFiles([asset.id], runID: nil, storageHealth: storageHealth)
    reloadAll()
    guard let rendered = mediaAssets.first(where: { $0.id == ids.first }) else { throw CocoaError(.fileReadUnknown) }
    return rendered
  }

  func saveVideoToDesktop(_ asset: MediaAsset) {
    let title = asset.title
    showOverlay("Saving video to Desktop…", symbol: "square.and.arrow.down", isWorking: true)
    Task {
      do {
        let movie = try await playableAsset(asset)
        let source = movie.localURL(), captions = movie.captionFiles()
        let saved = try await Task.detached(priority: .userInitiated) {
          try ManagedMediaStore.exportCopy(from: source, title: title, into: .desktopDirectory, captions: captions)
        }.value
        let label = saved.lastPathComponent + (captions.isEmpty ? "" : " and captions")
        showOverlay("Saved \(label) to Desktop", symbol: "checkmark.circle")
      } catch {
        showOverlay("Couldn’t save video to Desktop. \(error.localizedDescription)", symbol: "exclamationmark.triangle", isError: true)
      }
    }
  }

  func copyMediaAsset(_ asset: MediaAsset) {
    if asset.isLiveMotion {
      showOverlay("Rendering video to copy…", symbol: "film", isWorking: true)
      Task {
        do { copyMediaAsset(try await playableAsset(asset)) }
        catch { showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true) }
      }
      return
    }
    if MediaClipboard.copyAsset(asset) {
      let label = asset.kind == .image ? "Image copied — paste directly into web composers" : "\(asset.kind.displayName) copied"
      showOverlay(label, symbol: "doc.on.doc")
    } else {
      showOverlay("Couldn’t copy media: local file unavailable", symbol: "exclamationmark.triangle", isError: true)
    }
  }

  func copyMediaFile(_ asset: MediaAsset) {
    if MediaClipboard.copyFileURL(asset.localURL()) {
      showOverlay("File copied to clipboard", symbol: "doc.on.clipboard")
    } else {
      showOverlay("Couldn’t copy file: local file unavailable", symbol: "exclamationmark.triangle", isError: true)
    }
  }

  func copyImageData(_ data: Data) {
    if MediaClipboard.copyImageData(data) {
      showOverlay("Image copied — paste directly into web composers", symbol: "doc.on.doc")
    } else {
      showOverlay("Couldn’t copy image", symbol: "exclamationmark.triangle", isError: true)
    }
  }

  // MARK: - Analytics & Insights

  var analyticsDraft: ContentDraft? {
    get { drafts.first { $0.id == selections.analyticsDraftID } }
    set { selections.analyticsDraftID = newValue?.id }
  }

  var analyticsPosts: [PublishedPost] {
    guard let id = selections.analyticsDraftID else { return publishedPosts }
    return publishedPosts.filter { $0.draftID == id }
  }

  /// The report agent from Settings. Nil when it can't run.
  var reportAuthor: PostReportStore.Author? {
    if FineTextSession.current == .demo { return PostReportWriter.demoAuthor }
    guard let agent = preferences.agent(for: .report), workspace.providers.isAvailable(agent) else { return nil }
    return .init(name: workspace.providers.displayName(agent), isLocal: agent.isLocal) { [workspace] prompt, onDelta in
      try await Self.runTextGeneration(workspace: workspace, prompt: prompt, modelRef: agent, onText: onDelta).text
    }
  }

  func deletePublishedPost(_ post: PublishedPost) async -> Bool {
    do {
      try await PerformanceTrackingService.stop(post, delete: true)
      // Preserve unrelated edits before starting the deletion transaction.
      try context.save()
      let draftID = post.draftID, postID = post.id
      let remaining = publishedPosts.filter { $0.id != postID && $0.draftID == draftID && !$0.platform.isEmail }
      let overview = try draftID.flatMap { try ReportSubject.draft($0).saved(in: context) }
      let hasMeasurements = remaining.contains { $0.latestSnapshot != nil }
      try context.transaction {
        if let overview, !hasMeasurements { context.delete(overview) }
        let id = post.id
        for report in try context.fetch(FetchDescriptor<InsightReport>(predicate: #Predicate { $0.postID == id })) { context.delete(report) }
        context.delete(post)
      }
      postReports.cancel(.post(postID))
      reloadAll()
      if let draftID {
        postReports.cancel(.draft(draftID))
        if hasMeasurements && overview != nil { writeReports([.draft(draftID)], asked: false) }
      }
      showOverlay("Published record deleted", symbol: "trash")
      return true
    } catch {
      showOverlay("Couldn’t delete record: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
      return false
    }
  }

  func refreshPublishedAnalytics(manual: Bool = true) async {
    showOverlay("Refreshing analytics snapshots…", symbol: "arrow.clockwise", isWorking: true)
    let count = await performanceService.refreshDuePosts(posts: analyticsPosts, accounts: accounts, manual: manual)
    reloadAll()
    // The post on screen gets its report first.
    let refreshed = performanceService.refreshedPosts
    writeReports(for: refreshed.filter { $0.id == selectedPublishedPostID } + refreshed.filter { $0.id != selectedPublishedPostID })
    if let error = performanceService.lastError {
      showOverlay("Refreshed \(count). \(error)", symbol: "exclamationmark.triangle", isError: true)
      return
    }
    let paused = analyticsPosts.count(where: \.isTrackingPaused)
    showOverlay("Refreshed \(count) post\(count == 1 ? "" : "s")\(paused == 0 ? "" : ", \(paused) paused")", symbol: "checkmark.circle")
  }

  // MARK: - Provider bridge

  static func runTextGeneration(
    workspace: Workspace,
    prompt: String,
    modelRef: ModelRef?,
    onText: @escaping @MainActor @Sendable (String) -> Void = { _ in }
  ) async throws -> (text: String, modelID: String?, costUSD: Double?) {
    let providers = workspace.providers
    let chosen = modelRef ?? workspace.preferences.defaultAgent(.flowStep)
    guard let resolved = chosen ?? workspace.preferences.lastModel(.rewrite), providers.isAvailable(resolved) else {
      if let modelRef = chosen { throw WorkflowEngineError.modelUnavailable(modelRef.modelID) }
      return ("", nil, nil)
    }
    let messages = [ChatMessage(role: "user", content: prompt)]
    // Show the exchange live in the step inspector.
    let activity = AgentActivity.shared
    let reply = activity.request(prompt, model: resolved.modelID)
    let onDelta: @MainActor @Sendable (String) -> Void = {
      activity.stream($0, into: reply)
      onText($0)
    }
    do {
      let text: String
      var cost: Double?
      if providers.isAgent(resolved) {
        text = try await AgentTextSession.chat(
          client: providers.agentClient(for: resolved), messages: messages,
          model: CLIModels.explicitModel(resolved.modelID), status: "Generating…",
          onStatus: { _ in }, onThinking: { activity.think($0, into: reply) }, onDelta: onDelta
        )
      } else if resolved.isLocal {
        text = try await LocalLLM.shared.streamChat(model: resolved.modelID, messages: messages, onLoading: {}, onDelta: onDelta)
        cost = 0
      } else if providers.isFlowcy(resolved) {
        text = try await providers.flowcy.streamChat(modelID: resolved.modelID, messages: messages, onDelta: onDelta)
      } else {
        let client = try providers.client(for: resolved)
        text = try await client.streamChat(model: resolved.modelID, messages: messages, onUsage: { _ in }, onDelta: onDelta)
      }
      activity.finish(reply, text: text)
      return (text, resolved.modelID, cost)
    } catch {
      activity.finish(reply, text: nil, error: error)
      throw error
    }
  }

  @MainActor
  private static func runEmailSend(
    input: StepExecutionInput,
    container: ModelContainer
  ) async throws -> StepExecutionOutput {
    let context = container.mainContext
    let message = try EmailDeliveryService.buildMessage(
      for: input.step,
      draftTitle: input.draftTitle,
      body: input.upstreamText
    )
    let allAccounts = (try? StudioPersistence.accounts(in: context, session: .current)) ?? []
    let account = try EmailDeliveryService.resolveAccount(id: input.step.emailAccountID, in: allAccounts)
    guard account.publishingPermission.canDirectPublish else {
      throw EmailDeliveryError.authorizationExpired(
        "\(account.platform.displayName) account '\(account.handle)' needs permission to send email. Reconnect it in Accounts."
      )
    }

    let snapshot = PublishingAccountSnapshot(account)

    do {
      try Task.checkCancellation()
      let receipt = try await EmailDeliveryService.send(message, account: snapshot)
      return StepExecutionOutput(
        state: .completed,
        text: input.upstreamText,
        externalItemID: receipt.accountID.uuidString,
        externalJobID: receipt.remoteMessageID,
        modelID: "\(receipt.platform.displayName) · \(receipt.fromAddress)"
      )
    } catch let error as EmailDeliveryError {
      switch error {
      case .authorizationExpired(let detail):
        account.publishingPermission = .expired
        try? context.save()
        return StepExecutionOutput(
          state: .failed,
          text: input.upstreamText,
          errorMessage: detail
        )
      case .networkAmbiguous(let detail):
        return StepExecutionOutput(
          state: .needsVerification,
          text: input.upstreamText,
          errorMessage: detail
        )
      default:
        throw error
      }
    }
  }

  static func runImageGeneration(
    workspace: Workspace,
    prompt: String,
    aspectRatio: String,
    modelRef: ModelRef?,
    input: Data? = nil
  ) async throws -> Data? {
    let providers = workspace.providers
    let preferred = modelRef ?? workspace.preferences.lastModel(.image)
    guard let resolved = preferred, providers.isAvailable(resolved) else {
      if let modelRef { throw WorkflowEngineError.modelUnavailable(modelRef.modelID) }
      return nil
    }
    let size = ImageSize(aspectRatio: aspectRatio)
    if providers.isCodex(resolved) {
      guard let install = providers.codex else { throw CodexError.notInstalled }
      return try await CodexSession.generateImage(
        install: install, prompt: prompt + "\n\n" + Prompts.aspect(size), inputImage: input, size: size.value(for: resolved.modelID)
      ) { _ in }
    }
    let client = try providers.client(for: resolved)
    if let input {
      return try await client.editImage(model: resolved.modelID, image: input, prompt: prompt, size: size.value(for: resolved.modelID))
    }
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
