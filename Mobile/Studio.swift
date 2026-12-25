import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// The agent tools and chat are shared with the Mac app, where these names belong to larger controllers.
typealias StudioController = MobileStudio

@MainActor @Observable final class ProviderStore {
  let flowcy = FlowcyAccount.shared
}

/// What the editor, the flow panel and the assistant share on iPhone and iPad.
/// Lists are read from the store on each access, so they always match what `@Query` shows.
@MainActor @Observable final class MobileStudio {
  let context: ModelContext
  let storageHealth: StorageHealth
  let feedback: Feedback
  let preferences = Preferences()
  let providers = ProviderStore()
  let evidence: EvidenceClient
  let publishingService: PublishingService
  let insights = InsightDashboardStore()
  /// Text for the assistant's composer, handed over by another page.
  var agentPrompt: String?
  let postReports = PostReportStore()

  var destination: StudioDestination?
  var column = NavigationSplitViewColumn.sidebar
  var sidebar = NavigationSplitViewVisibility.all
  /// The draft in the editor, which is also the one the assistant works on by default.
  private(set) var activeDraftID: UUID?
  /// On iPhone the editor is a page above the draft list.
  var showsEditor = false
  /// The panel next to the editor. On iPhone it is a sheet.
  var panel: DraftPanel?
  /// The assistant outside the editor, opened from the sidebar.
  var showsAssistant = false
  var isCompact = UIDevice.current.userInterfaceIdiom == .phone
  var selectedWorkflowID: UUID?
  /// Passages selected in the editor, waiting for the assistant.
  var agentQueue: [DraftEditRequest] = []
  var rerunRequest: WorkflowRerunRequest?
  private(set) var executingRun: WorkflowRun?
  private var flowTask: Task<Void, Never>?
  var isExecutingFlow: Bool { flowTask != nil }

  init(context: ModelContext, storageHealth: StorageHealth, feedback: Feedback) {
    self.context = context
    self.storageHealth = storageHealth
    self.feedback = feedback
    publishingService = PublishingService(context: context)
    let flowcy = providers.flowcy
    evidence = .flowcy(isSignedIn: { flowcy.isSignedIn }, postSearch: { try await flowcy.webSearch(body: $0) })
    destination = .insights
    column = .detail
    if let first = drafts.first { select(first) }
  }

  // MARK: - Lists

  private func fetch<Model: PersistentModel>(_ sort: SortDescriptor<Model>) -> [Model] {
    (try? context.fetch(FetchDescriptor<Model>(sortBy: [sort]))) ?? []
  }

  var drafts: [ContentDraft] { fetch(SortDescriptor(\ContentDraft.updatedAt, order: .reverse)).filter { !$0.isArchived } }
  var draftFolders: [DraftFolder] { DraftGrouping.sortedFolders(fetch(SortDescriptor(\DraftFolder.name))) }
  var activeWorkflows: [Workflow] { fetch(SortDescriptor(\Workflow.updatedAt, order: .reverse)).filter { !$0.isDeleted } }
  var runs: [WorkflowRun] { fetch(SortDescriptor(\WorkflowRun.updatedAt, order: .reverse)) }
  var compositions: [PlatformComposition] { fetch(SortDescriptor(\PlatformComposition.updatedAt, order: .reverse)) }
  var mediaAssets: [MediaAsset] { fetch(SortDescriptor(\MediaAsset.createdAt, order: .reverse)) }
  var accounts: [PublishingAccount] { (try? StudioPersistence.accounts(in: context, session: .current)) ?? [] }
  var publishedPosts: [PublishedPost] { (try? StudioPersistence.posts(in: context, session: .current)) ?? [] }

  var activeDraft: ContentDraft? { drafts.first { $0.id == activeDraftID } }
  var selectedWorkflow: Workflow? {
    let flows = activeWorkflows
    return flows.first { $0.id == selectedWorkflowID } ?? flows.first
  }
  var activeRun: WorkflowRun? {
    guard let draft = activeDraft, let id = draft.latestRunID else { return nil }
    // The latest run may be on another device. Runs don't sync, so show the latest one here.
    return runs.first { $0.id == id && $0.draftID == draft.id } ?? runs.first { $0.draftID == draft.id }
  }

  /// The agent tools refresh the Mac's cached lists. There is nothing cached here.
  func reloadAll() {}

  func compositions(for runID: UUID?) -> [PlatformComposition] {
    guard let draft = activeDraft else { return [] }
    return compositions.filter { $0.draftID == draft.id && $0.runID == runID }
      .sorted { $0.destinationName.localizedStandardCompare($1.destinationName) == .orderedAscending }
  }

  func showOverlay(_ message: String, symbol: String, isWorking: Bool = false, isError: Bool = false) {
    feedback.show(message, symbol: symbol, error: isError, working: isWorking)
  }

  // MARK: - Drafts

  func select(_ draft: ContentDraft) {
    activeDraftID = draft.id
    selectedWorkflowID = draft.selectedWorkflowID
  }

  func selectAgentDraft(_ draft: ContentDraft) { select(draft) }

  func editDraft(_ draft: ContentDraft) {
    select(draft)
    destination = .drafts
    column = .detail
    showsEditor = true
    showsAssistant = false
    if isCompact { panel = nil }
  }

  /// Opens the draft a notification is about, with its flow next to it.
  func openGeneration(_ id: UUID, draftID: UUID) {
    guard let draft = drafts.first(where: { $0.id == draftID }) else { return }
    editDraft(draft)
    if runs.contains(where: { $0.id == id }) { panel = .flow }
  }

  /// Only one assistant is on screen at a time, so its confirmations have one place to appear.
  func openAssistant() {
    if !isCompact, destination == .drafts, activeDraft != nil { panel = .assistant } else { showsAssistant = true }
  }

  func folder(for draft: ContentDraft) -> DraftFolder? {
    guard let id = draft.folderID else { return nil }
    return draftFolders.first { $0.id == id }
  }

  func createDraft(in folder: DraftFolder? = nil) {
    let flow = selectedWorkflow
    let draft = ContentDraft(
      workflowID: flow?.id,
      enabledPlatforms: flow?.targetPlatforms ?? [.x, .linkedin, .youtube],
      folderID: folder?.id
    )
    draft.selectedWorkflowVersionNumber = flow?.currentVersionNumber
    context.insert(draft)
    let message = folder.map { "Created a draft in “\($0.displayName)”" } ?? "Created a draft"
    guard commit(message, symbol: "doc.badge.plus") else { return }
    editDraft(draft)
  }

  @discardableResult
  func createDraftFolder(name: String) -> DraftFolder? {
    let trimmed = DraftFolder.normalizedName(name)
    guard !trimmed.isEmpty else { return nil }
    let folder = DraftFolder(name: trimmed)
    context.insert(folder)
    return commit("Created folder “\(folder.displayName)”", symbol: "folder.badge.plus") ? folder : nil
  }

  @discardableResult
  func renameDraftFolder(_ folder: DraftFolder, to name: String) -> Bool {
    let trimmed = DraftFolder.normalizedName(name)
    guard !trimmed.isEmpty else { return false }
    folder.name = trimmed
    folder.updatedAt = .now
    return commit("Renamed folder to “\(folder.displayName)”", symbol: "folder")
  }

  func deleteDraftFolder(_ folder: DraftFolder) {
    let id = folder.id
    let name = folder.displayName
    for draft in drafts where draft.folderID == id { draft.folderID = nil }
    context.delete(folder)
    commit("Deleted folder “\(name)”", symbol: "trash")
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
    for draft in toMove { draft.folderID = targetID }
    let message: String
    let symbol: String
    if let folder {
      message = toMove.count == 1 ? "Moved to “\(folder.displayName)”" : "Moved \(toMove.count) drafts to “\(folder.displayName)”"
      symbol = "folder"
    } else {
      message = toMove.count == 1 ? "Removed from folder" : "Removed \(toMove.count) drafts from folder"
      symbol = "folder.badge.minus"
    }
    return commit(message, symbol: symbol)
  }

  /// Keeps typing out of the undo and feedback paths. The editor calls this shortly after the last change.
  func autosave() {
    guard context.hasChanges else { return }
    do { try context.save() } catch { feedback.show("Couldn’t save draft: \(error.localizedDescription)", error: true) }
  }

  func saveDraft(_ draft: ContentDraft, successMessage: String? = nil) {
    draft.updatedAt = .now
    commit(successMessage ?? "Draft saved", symbol: "checkmark.circle")
  }

  func deleteDraft(_ draft: ContentDraft) {
    let id = draft.id, images = draft.imageDirectory
    draft.deleteVersions(in: context)
    draft.deleteStoredImages(in: context)
    context.delete(draft)
    guard commit("Draft deleted", symbol: "trash") else { return }
    try? FileManager.default.removeItem(at: images)
    agentQueue.removeAll { $0.draftID == id }
    guard activeDraftID == id else { return }
    showsEditor = false
    activeDraftID = nil
    if !isCompact, let next = drafts.first { select(next) }
  }

  @discardableResult
  func reviseDraft(_ draft: ContentDraft, title: String? = nil, text: String, source: DraftChangeSource,
                   note: String = "", message: String) -> DraftVersion? {
    guard let version = draft.revise(title: title, text: text, source: source, note: note, in: context) else { return nil }
    return commit(message, symbol: source.symbolName) ? version : nil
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
    saveDraft(draft, successMessage: "Undid the change")
  }

  @discardableResult
  func saveReference(_ reference: DraftReference, in draft: ContentDraft) -> DraftReference {
    let updating = draft.references.contains { $0.id == reference.id }
    let saved = draft.saveReference(reference)
    saveDraft(draft, successMessage: updating ? "Updated reference" : "Added reference")
    return saved
  }

  func removeReference(_ reference: DraftReference, from draft: ContentDraft) {
    draft.removeReference(reference.id)
    saveDraft(draft, successMessage: "Removed reference")
  }

  func queueAgentEdit(_ request: DraftEditRequest) {
    // The assistant opens next and shows the queue, so this needs no message.
    agentQueue.append(request)
    Haptics.success()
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

  @discardableResult
  private func commit(_ message: String, symbol: String) -> Bool {
    do {
      try context.save()
      showOverlay(message, symbol: symbol)
      return true
    } catch {
      context.rollback()
      feedback.show("Couldn’t save: \(error.localizedDescription)", error: true)
      return false
    }
  }

  // MARK: - Checks

  /// Proofreading and fact checks. The text is never changed here, only marked up.
  func check(_ input: StepExecutionInput) async throws -> (markup: String, references: [VerifiedClaimPayload]) {
    let provider = textProvider()
    guard provider.isReady else { throw CheckError("Sign in to Flowcy or add a text model in Settings first.") }
    return try await provider.check(input, client: evidence)
  }

  // MARK: - Flows

  @discardableResult
  func createWorkflow(name: String, summary: String, platforms: [PublishingPlatform], translateBeforeSplit: Bool,
                      languageCode: String?) -> Workflow {
    let platforms = platforms.filter { $0 != .custom }.isEmpty ? [.x, .linkedin] : platforms.filter { $0 != .custom }
    let language = languageCode.flatMap { $0.isEmpty ? nil : Language.named(code: $0) }
    var steps = [WorkflowStepDefinition(kind: .originalText, title: "Original text", orderIndex: 0)]
    if translateBeforeSplit, let language {
      steps.append(.init(kind: .translate, title: "Translate → \(language.name)", orderIndex: 1, targetLanguageCode: language.code))
    }
    steps.append(.init(kind: .splitByPlatform, title: "Split by platform", orderIndex: steps.count, splitPlatforms: platforms))
    for platform in platforms {
      steps.append(.init(kind: .rewrite, title: "Rewrite", branchPlatform: platform, orderIndex: 0,
                         instructions: "Adapt for \(platform.displayName).", presetID: platform.defaultPresetID))
      if !translateBeforeSplit, let language {
        steps.append(.init(kind: .translate, title: "Translate → \(language.name)", branchPlatform: platform, orderIndex: 1,
                           targetLanguageCode: language.code))
      }
    }
    let flow = Workflow(name: name.trimmed.isEmpty ? "Untitled Flow" : name.trimmed, summary: summary.trimmed)
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, changeNote: "Created flow",
                                         steps: WorkflowGraphBuilder.addingComposePosts(to: steps)))
    context.insert(flow)
    if commit("Created flow “\(flow.name)”", symbol: "arrow.triangle.branch") { selectedWorkflowID = flow.id }
    return flow
  }

  @discardableResult
  func saveNewVersion(of flow: Workflow, steps: [WorkflowStepDefinition], changeNote: String) -> WorkflowVersion? {
    let previous = flow.targetPlatforms
    let number = flow.currentVersionNumber + 1
    let version = WorkflowVersion(workflowID: flow.id, versionNumber: number,
                                  changeNote: changeNote.trimmed.isEmpty ? "Updated steps" : changeNote.trimmed, steps: steps)
    flow.versions.append(version)
    flow.currentVersionNumber = number
    flow.updatedAt = .now
    let removed = Set(previous).subtracting(version.targetPlatforms)
    for draft in drafts where draft.selectedWorkflowID == flow.id { draft.removeFlowPlatforms(removed) }
    if let draft = activeDraft, draft.selectedWorkflowID == flow.id {
      draft.enabledPlatforms += version.targetPlatforms.filter { !previous.contains($0) }
    }
    return commit("Saved \(flow.name) v\(number)", symbol: "checkmark.circle") ? version : nil
  }

  /// Runs, drafts and posts made with the flow are kept.
  func deleteWorkflow(_ flow: Workflow) {
    flow.isDeleted = true
    flow.updatedAt = .now
    commit("Removed “\(flow.name)”", symbol: "trash")
  }

  func textProvider() -> MobileTextProvider { MobileTextProvider(flowcy: providers.flowcy) }

  /// Reports use the text model from Settings. Nil when there is none.
  var reportAuthor: PostReportStore.Author? {
    if FineTextSession.current == .demo { return PostReportWriter.demoAuthor }
    let provider = textProvider()
    guard provider.isReady else { return nil }
    return .init(name: provider.model, isLocal: false) { try await provider.generate($0, onDelta: $1) }
  }

  /// Steps the phone can't run, such as video. Nil when the flow can start.
  func flowProblem(for draft: ContentDraft, flow: Workflow?) -> String? {
    guard let version = flow?.currentVersion, !version.steps.isEmpty else { return "Choose a flow with steps." }
    if draft.plainText.trimmed.isEmpty { return "Write something in this draft first." }
    if !version.targetPlatforms.isEmpty && draft.enabledPlatforms.isEmpty { return "Turn on at least one platform." }
    let steps = WorkflowExecutionEngine.effectiveSteps(from: version.steps, enabledPlatforms: draft.enabledPlatforms,
                                                       temporaryBranches: draft.temporaryBranches)
    let unsupported = steps.filter { !MobileTextProvider.supports($0) }
    if !unsupported.isEmpty {
      return "Requires Mac: " + Set(unsupported.map(\.displayLabel)).sorted().joined(separator: ", ")
    }
    guard steps.contains(where: { $0.kind.isPaidOrExternal }) else { return nil }
    if !storageHealth.isPersistent { return "Generation is paused in a temporary session." }
    return textProvider().isReady ? nil : "Sign in to Flowcy or add a text model in Settings."
  }

  func runFlowForActiveDraft() async {
    guard let draft = activeDraft else { return }
    await runFlow(selectedWorkflow, draft: draft)
  }

  func runFlow(_ flow: Workflow?, draft: ContentDraft) async {
    guard !isExecutingFlow else { return }
    if let problem = flowProblem(for: draft, flow: flow) { return feedback.show(problem, error: true) }
    guard let flow, let steps = flow.currentVersion?.steps else { return }
    let engine = WorkflowExecutionEngine(context: context, executor: textProvider())
    do { try await execute(engine.createRun(for: draft, workflow: flow, baseSteps: steps), draft: draft, with: engine) }
    catch { feedback.show(error.localizedDescription, error: true) }
  }

  func resumeRun(_ run: WorkflowRun, draft: ContentDraft, scope: WorkflowExecutionScope = .resume) async {
    guard !isExecutingFlow else { return }
    let flow = activeWorkflows.first { $0.id == run.workflowID }
    if let flow, flow.currentVersionNumber != run.workflowVersionNumber,
       let problem = flowProblem(for: draft, flow: flow) {
      return feedback.show(problem, error: true)
    }
    let engine = WorkflowExecutionEngine(context: context, executor: textProvider())
    do {
      try engine.applyLatestSettings(to: run, draft: draft, workflow: flow)
      await execute(run, draft: draft, with: engine, scope: scope)
    } catch {
      feedback.show(error.localizedDescription, error: true)
    }
  }

  func stopFlow() { flowTask?.cancel() }

  private func execute(_ run: WorkflowRun, draft: ContentDraft, with engine: WorkflowExecutionEngine, scope: WorkflowExecutionScope = .resume) async {
    showOverlay("Running \(run.workflowName)…", symbol: "play.circle", isWorking: true)
    executingRun = run
    GenerationNotifier.shared.prepare()
    let background = UIApplication.shared.beginBackgroundTask(withName: "Flow")
    let task = Task {
      do {
        _ = try await engine.execute(run: run, originalText: run.sourceText(for: draft), draftTitle: draft.title,
                                     storageHealth: storageHealth, scope: scope)
        if let conflict = engine.outputConflict, let step = run.frozenSteps.first(where: { $0.id == conflict.stepID }) {
          feedback.show("Output mismatch", error: true)
          rerunRequest = WorkflowRerunRequest(run: run, step: step, conflict: conflict)
          return
        }
        GenerationNotifier.shared.send(.init(flow: run))
        let failed = run.currentResults.contains { $0.state == .failed }
        feedback.show("\(run.status.displayName) · \(run.completedStepCount) of \(run.totalActiveStepCount) complete\(run.postsNotice)", error: failed)
      } catch {
        if !Task.isCancelled { GenerationNotifier.shared.send(.init(flow: run, error: error)) }
        feedback.show(Task.isCancelled ? "Flow stopped" : error.localizedDescription, error: !Task.isCancelled)
      }
    }
    flowTask = task
    // The assistant's Stop button cancels the flow it started.
    await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    flowTask = nil
    executingRun = nil
    UIApplication.shared.endBackgroundTask(background)
  }

  // MARK: - Publishing

  func refreshPublishedAnalytics() async {
    showOverlay("Refreshing analytics…", symbol: "arrow.clockwise", isWorking: true)
    let posts = publishedPosts, paused = posts.count(where: \.isTrackingPaused)
    let service = PerformanceTrackingService(context: context)
    let count = await service.refreshDuePosts(posts: posts, accounts: accounts, manual: true)
    writeReports(for: service.refreshedPosts)
    if let error = service.lastError { showOverlay(error, symbol: "exclamationmark.triangle", isError: true); return }
    showOverlay("Refreshed \(count) post\(count == 1 ? "" : "s")\(paused == 0 ? "" : ", \(paused) paused")", symbol: "checkmark.circle")
  }

  func publishSelected(_ selected: [(composition: PlatformComposition, accountID: UUID)]) async {
    showOverlay("Publishing \(selected.count) post\(selected.count == 1 ? "" : "s")…", symbol: "paperplane.fill", isWorking: true)
    let run = activeRun, flow = selectedWorkflow, accounts = accounts, assets = mediaAssets
    var published = 0
    var processing = 0
    var failures: [String] = []
    for (post, accountID) in selected {
      guard let account = accounts.publishingAccount(for: post.platform, id: accountID) else {
        failures.append("\(post.destinationName): no connected account")
        continue
      }
      do {
        let media = post.mediaAssetIDs.compactMap { id in assets.first { $0.id == id } }
        let (attempt, result) = try await publishingService.publish(
          composition: post, mediaAssets: media, account: account, workflowName: run?.workflowName ?? flow?.name ?? "Manual",
          workflowVersionNumber: run?.workflowVersionNumber ?? flow?.currentVersionNumber ?? 1, storageHealth: storageHealth)
        if result != nil || attempt.state == .published { published += 1 }
        else if attempt.state == .processing { processing += 1 }
        else if let message = attempt.errorMessage { failures.append("\(post.destinationName): \(message)") }
      } catch { failures.append("\(post.destinationName): \(error.localizedDescription)") }
    }
    if failures.isEmpty && processing > 0 { return feedback.show("Published \(published), processing \(processing)", symbol: "clock") }
    feedback.show(failures.isEmpty ? "Published \(published) post\(published == 1 ? "" : "s")" : failures.joined(separator: "\n"),
                  error: !failures.isEmpty)
  }
}

extension StudioAgentTools {
  static let mobileInstructions = """
  The user is on iPhone or iPad. Flows here can run text steps, translation, rewriting, Update Draft and Loop. \
  Research checks, images, narration, music and video steps need the Mac app: you can add them to a flow, but say so \
  and don't run it. Keep replies short enough for a small screen.
  """
}

// MARK: - Counterparts of Mac helpers used by shared views

@MainActor enum Haptics {
  static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
  static func select() { UISelectionFeedbackGenerator().selectionChanged() }
  static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
  static func failure() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
}

@MainActor enum MediaClipboard {
  @discardableResult
  static func copyImage(from url: URL) async -> Bool {
    guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return false }
    UIPasteboard.general.image = image
    return true
  }
}
