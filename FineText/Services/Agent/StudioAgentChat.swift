import Foundation
import Observation
import RxAgentSDK
import SwiftData
#if os(iOS)
import UIKit
#endif

/// Central `@Observable` controller for FineText's dedicated Agent Chat window.
/// Supports all local coding agents (Codex, Claude Code, Google Antigravity, ACP agents)
/// and the user's Flowcy subscription behind one unified `RxAgentSDK` event stream and toolset.
/// iPhone and iPad can't launch coding agents, so there it always runs on Flowcy.
@MainActor @Observable final class StudioAgentChat: StudioAgentInteractionHost {
  enum Source: String, CaseIterable, Sendable {
    #if os(macOS)
    case local
    #endif
    case flowcy

    var title: String {
      switch self {
      #if os(macOS)
      case .local: "Coding Agents"
      #endif
      case .flowcy: "Flowcy"
      }
    }

    var icon: String {
      switch self {
      #if os(macOS)
      case .local: "terminal"
      #endif
      case .flowcy: "cloud"
      }
    }
  }

  enum Sheet: String, Identifiable {
    case agents
    case flowcy
    var id: String { rawValue }
  }

  private struct SavedPreference: Codable {
    var source: String
    var flowcyModel: String?
    var localClient: String?
    var localModel: String?
    var effort: String?
    var fast: Bool?
  }

  private static let preferenceKey = "agentChatPreference"

  let studio: StudioController
  let providers: ProviderStore
  #if os(macOS)
  /// Set when this chat refines one video instead of the whole workspace.
  let video: VideoRefinement?
  let local = StudioLocalAgents()
  private var isWorkspaceChat: Bool { video == nil }

  var source: Source = .local
  private var appliedVideoModel: VideoModel?
  private static let workingDirectory = StudioLocalAgents.workingDirectory
  #else
  private let isWorkspaceChat = true
  var source: Source = .flowcy
  private static let workingDirectory = FileManager.default.temporaryDirectory.appending(path: "FineTextAgent", directoryHint: .isDirectory)
  #endif
  var flowcyModel = ""
  private var preferredFlowcyModel: String?

  var messages: [AgentMessage] = []
  /// Live message being streamed during the active turn (tool calls + text deltas).
  var streamingMessage: AgentMessage?
  /// Validated JSON-rendered UI cards keyed by assistant message ID.
  var uiCardsByMessageID: [UUID: [AgentUICard]] = [:]
  /// JSON UI cards emitted during the currently streaming turn.
  var pendingUICards: [AgentUICard] = []
  /// Draft edits shown as diffs under the reply that made them.
  var changesByMessageID: [UUID: [DraftChange]] = [:]
  var pendingChanges: [DraftChange] = []
  /// Send the queued passages as soon as the current reply ends.
  private(set) var sendsQueueNext = false
  /// Currently presented dialog-mode or expanded JSON UI card.
  var presentedDialogUI: AgentUICard?

  /// Pending interactive prompts that suspend the corresponding tool call until the user responds.
  var pendingQuestion: AgentQuestionPrompt?
  var pendingPublish: AgentPublishConfirmationPrompt?
  var pendingAddAccount: AgentAddAccountPrompt?

  var sheet: Sheet?
  private(set) var queuedTurns: [Agent.QueuedTurn] = []
  var draft = ""
  var attachments: [AgentAttachment] = []
  var error: String?

  private var turnTask: Task<Void, Never>?
  private var activeTurnCancel: (@Sendable () async -> Void)?
  private var questionContinuation: CheckedContinuation<[[String]]?, Never>?
  private var publishContinuation: CheckedContinuation<[(compositionID: UUID, accountID: UUID)]?, Never>?
  private var addAccountContinuation: CheckedContinuation<UUID?, Never>?

  var busy: Bool { turnTask != nil }
  var flowcy: FlowcyAccount { providers.flowcy }

  private var legacyChatURL: URL {
    FineTextSession.supportDirectory
      .appending(path: "FineText", directoryHint: .isDirectory)
      .appending(path: "agent-chat.json")
  }

  #if os(macOS)
  init(studio: StudioController, providers: ProviderStore, video: VideoRefinement? = nil) {
    self.studio = studio
    self.providers = providers
    self.video = video

    if let saved = Self.savedPreference {
      source = Source(rawValue: saved.source) ?? .local
      preferredFlowcyModel = saved.flowcyModel
      flowcyModel = saved.flowcyModel ?? ""
      local.restore(
        client: saved.localClient.map { AgentClientID($0) },
        model: saved.localModel,
        effort: saved.effort,
        fast: saved.fast
      )
    } else if providers.flowcy.isSignedIn {
      source = .flowcy
    }

    useVideoModel()
    syncFlowcyModelSelection()
    restoreLastSession()
  }
  #else
  init(studio: StudioController, providers: ProviderStore) {
    self.studio = studio
    self.providers = providers
    preferredFlowcyModel = Self.savedPreference?.flowcyModel
    flowcyModel = preferredFlowcyModel ?? ""
    syncFlowcyModelSelection()
    restoreLastSession()
  }
  #endif

  #if os(iOS)
  static var savedFlowcyModel: String? { savedPreference?.flowcyModel }
  #endif

  private static var savedPreference: SavedPreference? {
    DefaultsKey.store.data(forKey: preferenceKey).flatMap { try? JSONDecoder().decode(SavedPreference.self, from: $0) }
  }

  // MARK: - Provider & Model Selection

  var modelName: String {
    switch source {
    #if os(macOS)
    case .local:
      return local.modelName
    #endif
    case .flowcy:
      if flowcyModel.isEmpty { return "Flowcy" }
      return flowcy.alias(for: flowcyModel) ?? flowcyModel
    }
  }

  #if os(macOS)
  var localEffortLabel: String? { effortLabel(for: local.effort) }

  func effortLabel(for effort: String?) -> String? {
    guard source == .local, !local.levels.isEmpty else { return nil }
    return local.levels.first { $0.id == effort }?.displayName ?? "Default"
  }
  #endif

  var notice: String? {
    switch source {
    #if os(macOS)
    case .local:
      return local.notice
    #endif
    case .flowcy:
      if !flowcy.isConfigured {
        return "Flowcy OAuth is not configured in this build."
      }
      if !flowcy.isSignedIn {
        return "Sign in to Flowcy to use your subscription."
      }
      if flowcy.isLimitReached {
        return "Flowcy allowance limit reached."
      }
      if let err = flowcy.modelError ?? flowcy.usageError {
        return err
      }
      if flowcy.models.isEmpty && !flowcy.loadingModels {
        return "No Flowcy models available."
      }
      return nil
    }
  }

  #if os(macOS)
  /// The model a video chat starts with: the one that made the video.
  /// Nil when this chat can't run it, such as a model from a custom API.
  var videoModel: VideoModel? {
    guard let ref = video?.modelRef else { return nil }
    if providers.isFlowcy(ref) { return .flowcy(ref.modelID) }
    guard let id = providers.agentID(for: ref) else { return nil }
    // Flows identify an installed agent by its profile, this chat by its registry entry.
    let profile = local.manager.profiles.first { AgentClientID.acp($0.id) == id }
    return .local(profile?.installation.registryID.map { .acp($0) } ?? id, CLIModels.explicitModel(ref.modelID))
  }

  enum VideoModel: Equatable {
    case flowcy(String)
    case local(AgentClientID, String?)
  }

  /// Follow the video's model until it is made with another one. A model picked in the chat stays until then.
  func useVideoModel() {
    guard let model = videoModel, model != appliedVideoModel else { return }
    appliedVideoModel = model
    switch model {
    case .flowcy(let id):
      flowcyModel = id
      source = .flowcy
    case .local(let client, let id):
      local.select(client, model: id)
      source = .local
    }
  }
  #endif

  func remember() {
    // A video's model belongs to that video, not to the workspace chat.
    guard isWorkspaceChat else { return }
    if !flowcyModel.isEmpty { preferredFlowcyModel = flowcyModel }
    #if os(macOS)
    let pref = SavedPreference(
      source: source.rawValue,
      flowcyModel: preferredFlowcyModel,
      localClient: local.clientID.rawValue,
      localModel: local.model,
      effort: local.effort,
      fast: local.fast
    )
    #else
    let pref = SavedPreference(source: source.rawValue, flowcyModel: preferredFlowcyModel)
    #endif
    if let data = try? JSONEncoder().encode(pref) {
      DefaultsKey.store.set(data, forKey: Self.preferenceKey)
    }
  }

  func choose(_ newSource: Source) {
    source = newSource
    remember()
  }

  func choose(flowcy modelID: String) {
    flowcyModel = modelID
    source = .flowcy
    remember()
  }

  func refreshFlowcy() async {
    guard flowcy.isSignedIn else { return }
    await flowcy.loadModels()
    await flowcy.loadUsage()
    syncFlowcyModelSelection()
  }

  func syncFlowcyModelSelection() {
    let available = flowcy.models.map(\.modelId)
    guard !available.isEmpty else { return }
    if !available.contains(flowcyModel) {
      flowcyModel = preferredFlowcyModel.flatMap { available.contains($0) ? $0 : nil } ?? available[0]
    }
  }

  // MARK: - Interactive Host Protocol

  func presentQuestion(_ prompt: AgentQuestionPrompt) async -> [[String]]? {
    cancelQuestion()
    return await withCheckedContinuation { continuation in
      pendingQuestion = prompt
      questionContinuation = continuation
    }
  }

  func answerQuestion(_ answers: [[String]]) {
    guard let continuation = questionContinuation else { return }
    questionContinuation = nil
    pendingQuestion = nil
    continuation.resume(returning: answers)
  }

  func cancelQuestion() {
    guard let continuation = questionContinuation else { return }
    questionContinuation = nil
    pendingQuestion = nil
    continuation.resume(returning: nil)
  }

  func presentPublishConfirmation(
    compositions: [PlatformComposition],
    initialChoices: [UUID: UUID]
  ) async -> [(compositionID: UUID, accountID: UUID)]? {
    cancelPublish()
    return await withCheckedContinuation { continuation in
      pendingPublish = AgentPublishConfirmationPrompt(
        compositions: compositions,
        initialChoices: initialChoices
      )
      publishContinuation = continuation
    }
  }

  func confirmPublish(_ eligible: [(composition: PlatformComposition, accountID: UUID)]) {
    guard let continuation = publishContinuation else { return }
    publishContinuation = nil
    pendingPublish = nil
    let pairs = eligible.map { (compositionID: $0.composition.id, accountID: $0.accountID) }
    continuation.resume(returning: pairs)
  }

  func cancelPublish() {
    guard let continuation = publishContinuation else { return }
    publishContinuation = nil
    pendingPublish = nil
    continuation.resume(returning: nil)
  }

  func presentAddAccount(platform: PublishingPlatform, alias: String) async -> UUID? {
    cancelAddAccount()
    return await withCheckedContinuation { continuation in
      pendingAddAccount = AgentAddAccountPrompt(initialPlatform: platform, initialAlias: alias)
      addAccountContinuation = continuation
    }
  }

  func completeAddAccount(result: OAuthAuthorizationResult, alias: String?) {
    let account = PublishingAccount(
      platform: result.platform,
      handle: result.handle,
      displayName: result.displayName,
      alias: alias,
      accountKind: result.accountKind,
      remoteAccountID: result.remoteAccountID,
      grantedScopes: result.grantedScopes,
      publishingPermission: result.publishingPermission,
      analyticsPermission: result.analyticsPermission,
      tokenExpiresAt: result.expiresAt,
      isSimulated: false
    )
    account.lastVerifiedAt = .now
    studio.context.insert(account)
    do {
      try studio.context.save()
      OAuthPKCEHelper.storeTokens(
        for: account,
        accessToken: result.accessToken,
        refreshToken: result.refreshToken
      )
      studio.reloadAll()
      studio.showOverlay("Connected \(account.platform.displayName) (\(account.handle))", symbol: "checkmark.circle")
      guard let continuation = addAccountContinuation else { return }
      addAccountContinuation = nil
      pendingAddAccount = nil
      continuation.resume(returning: account.id)
    } catch {
      studio.context.delete(account)
      studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
      cancelAddAccount()
    }
  }

  func cancelAddAccount() {
    guard let continuation = addAccountContinuation else { return }
    addAccountContinuation = nil
    pendingAddAccount = nil
    continuation.resume(returning: nil)
  }

  func attachUICard(_ card: AgentUICard) {
    pendingUICards.append(card)
    if card.presentation == .dialog {
      presentedDialogUI = card
    }
  }

  /// A turn that edits one draft several times shows a single diff.
  func attachDraftChange(_ change: DraftChange) {
    if let index = pendingChanges.firstIndex(where: { $0.draftID == change.draftID }) {
      pendingChanges[index].merge(change)
    } else {
      pendingChanges.append(change)
    }
  }

  // MARK: - Messaging & Turns

  /// Passages waiting for this chat. A video's chat never takes them.
  var queue: [DraftEditRequest] { isWorkspaceChat ? studio.agentQueue : [] }

  @ObservationIgnored private var takenPrompt: String?

  /// Moves a prompt from another page into the composer, after anything typed there. An earlier one left as it came is replaced.
  func takePrompt() {
    guard isWorkspaceChat, let prompt = studio.agentPrompt else { return }
    studio.agentPrompt = nil
    draft = draft.trimmed.isEmpty || draft == takenPrompt ? prompt : draft + "\n\n" + prompt
    takenPrompt = draft
  }

  func sendQueue() {
    if busy { sendsQueueNext.toggle() } else { send() }
  }

  func removeQueued(_ request: DraftEditRequest) {
    studio.agentQueue.removeAll { $0.id == request.id }
    if studio.agentQueue.isEmpty { sendsQueueNext = false }
  }

  func stop() {
    sendsQueueNext = false
    cancelQuestion()
    cancelPublish()
    cancelAddAccount()
    turnTask?.cancel()
    #if os(macOS)
    video?.renderTurn.cancel()
    #endif
    if let cancel = activeTurnCancel {
      Task { await cancel() }
    }
  }

  func attach(_ items: [AgentAttachment]) {
    attachments.append(contentsOf: items)
  }

  func detach(_ attachment: AgentAttachment) {
    attachments.removeAll { $0.id == attachment.id }
  }

  func send() {
    let text = draft.trimmed
    guard !text.isEmpty || !attachments.isEmpty || (!busy && !queue.isEmpty) else { return }
    if busy {
      queuedTurns.append(.init(text: text, attachments: attachments))
    } else {
      guard readyForTurn else { return }
      beginTurn(text: text, turnAttachments: attachments, requests: queue)
    }
    draft = ""
    attachments = []
  }

  func removeQueuedTurn(_ id: UUID) {
    queuedTurns.removeAll { $0.id == id }
  }

  private var readyForTurn: Bool {
    switch source {
    #if os(macOS)
    case .local:
      guard local.ready else {
        sheet = .agents
        return false
      }
    #endif
    case .flowcy:
      syncFlowcyModelSelection()
      guard flowcy.isSignedIn, !flowcyModel.isEmpty, !flowcy.isLimitReached else {
        sheet = .flowcy
        return false
      }
    }

    return true
  }

  /// A queued turn owns its submitted text. Never consume a newer draft when a reply ends.
  private func advanceQueue(afterSuccess success: Bool) {
    if success && (!queuedTurns.isEmpty || sendsQueueNext) && readyForTurn {
      if sendsQueueNext && !queue.isEmpty {
        beginTurn(text: "", turnAttachments: [], requests: queue)
        return
      }
      if !queuedTurns.isEmpty {
        let next = queuedTurns.removeFirst()
        beginTurn(text: next.text, turnAttachments: next.attachments, requests: [])
        return
      }
    }
    sendsQueueNext = false
    guard !queuedTurns.isEmpty else { return }
    // Stop, failure or sign-out: keep pending messages available for review.
    draft = (queuedTurns.map(\.text) + [draft]).filter { !$0.isEmpty }.joined(separator: "\n\n")
    attachments = queuedTurns.flatMap(\.attachments) + attachments
    queuedTurns = []
  }

  private func beginTurn(text: String, turnAttachments: [AgentAttachment], requests: [DraftEditRequest]) {
    let priorHistory = messages
    let userMessage = AgentMessage(
      role: .user,
      blocks: [.text(id: UUID(), (requests.map(\.summary) + (text.isEmpty ? [] : [text])).joined(separator: "\n\n"))],
      attachments: turnAttachments
    )
    messages.append(userMessage)
    if !requests.isEmpty { studio.agentQueue = [] }
    sendsQueueNext = false
    pendingChanges = []
    pendingUICards = []
    streamingMessage = AgentMessage(role: .assistant, isStreaming: true)

    #if os(iOS)
    // Give a reply time to arrive when the user switches apps.
    let background = UIApplication.shared.beginBackgroundTask(withName: "Agent reply")
    #endif
    turnTask = Task {
      var success = false
      defer {
        #if os(iOS)
        UIApplication.shared.endBackgroundTask(background)
        #endif
        turnTask = nil
        activeTurnCancel = nil
        streamingMessage = nil
        advanceQueue(afterSuccess: success && !Task.isCancelled)
      }
      do {
        let reply = try await runTurn(
          prompt: DraftEditRequest.prompt(for: requests, message: text),
          attachments: turnAttachments,
          history: priorHistory
        )
        let cards = pendingUICards
        pendingUICards = []
        if !cards.isEmpty {
          uiCardsByMessageID[reply.id] = cards
        }
        keepChanges(for: reply.id)
        messages.append(reply)
        success = true
      } catch is CancellationError {
        finalizeCancelledTurn(originalPrompt: text, originalAttachments: turnAttachments, requests: requests)
      } catch {
        finalizeFailedTurn(
          error: error,
          originalPrompt: text,
          originalAttachments: turnAttachments,
          requests: requests
        )
        sendsQueueNext = false
      }
      persistChat()
      if source == .flowcy, !Task.isCancelled {
        await refreshFlowcy()
      }
    }
  }

  #if os(macOS)
  /// The model can finish its turn (and release its MCP server) as soon as the export
  /// is queued. Keep Stop and the transcript active until the local task finishes.
  private func runTurn(prompt: String, attachments: [AgentAttachment], history: [AgentMessage]) async throws -> AgentMessage {
    var reply: AgentMessage
    do {
      reply = try await executeTurn(prompt: prompt, attachments: attachments, history: history)
    } catch {
      guard let turn = video?.renderTurn, turn.submitted else {
        video?.renderTurn.cancel()
        throw error
      }
      // A disconnected model cannot undo an export that FineText has already accepted.
      reply = streamingMessage ?? AgentMessage(role: .assistant)
      reply.isStreaming = false
    }
    guard let turn = video?.renderTurn else { return reply }
    activeTurnCancel = nil
    if turn.submitted { streamingMessage = renderMessage(reply) }
    do {
      if let status = try await turn.finish() {
        reply = renderMessage(reply, result: status)
        reply.blocks.append(.text(id: UUID(), status))
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      reply.blocks.append(.text(id: UUID(), "Export failed. \(error.localizedDescription)"))
      reply = renderMessage(reply, result: error.localizedDescription, failed: true)
    }
    return reply
  }

  /// The MCP receipt is only an acknowledgement. Drive the card from the actual export.
  private func renderMessage(_ message: AgentMessage, result: String? = nil, failed: Bool = false) -> AgentMessage {
    var message = message
    var finalCard: AgentBlock?
    message.blocks = message.blocks.compactMap { block in
      guard var call = block.toolCall, MCPToolName.bare(call.name) == "render_video", !call.isError else { return block }
      call.result = result
      call.isError = failed
      // A failed tool followed by a reply looks like a retry. This failure is final.
      if failed { finalCard = .toolCall(call); return nil }
      return .toolCall(call)
    }
    if let finalCard { message.blocks.append(finalCard) }
    return message
  }
  #else
  private func runTurn(prompt: String, attachments: [AgentAttachment], history: [AgentMessage]) async throws -> AgentMessage {
    try await executeTurn(prompt: prompt, attachments: attachments, history: history)
  }
  #endif

  private func executeTurn(
    prompt: String,
    attachments: [AgentAttachment],
    history: [AgentMessage]
  ) async throws -> AgentMessage {
    #if os(macOS)
    let tools = video?.tools(host: self) ?? StudioAgentTools.makeTools(studio: studio, host: self)
    #else
    let tools = StudioAgentTools.makeTools(studio: studio, host: self)
    #endif
    try Task.checkCancellation()
    let toolNames = tools.map(\.name)
    let threadID = AgentThreadID()
    try FileManager.default.createDirectory(at: Self.workingDirectory, withIntermediateDirectories: true)
    let toolContext = AgentToolContext(threadID: threadID, workingDirectory: Self.workingDirectory)

    let client: any AgentClient
    let request: AgentSendRequest
    #if os(macOS)
    let contextText = buildContextText(history: source == .local ? history : [])
    var publishedLocalServer = false

    var attachments = attachments
    // Coding agents accept images. Hosted Flowcy models may be text only.
    if source == .local, let frames = await video?.frames() { attachments.append(frames) }
    #else
    let contextText = buildContextText(history: [])
    #endif

    switch source {
    case .flowcy:
      let flowcyAccount = flowcy
      let chosenModel = flowcyModel
      let modelOptions = flowcyAccount.models.map { AgentModelOption(id: $0.modelId, displayName: $0.alias) }
      client = OpenAIChatClient(
        id: AgentClientID("flowcy"),
        displayName: "Flowcy",
        configuration: .hosted(
          model: chosenModel,
          extraBody: ["stream": .bool(false)],
          modelOptions: modelOptions
        ) { body in
          try await flowcyAccount.chatCompletions(body: body)
        }
      )
      request = AgentSendRequest(
        threadID: threadID,
        prompt: prompt,
        attachments: attachments,
        workingDirectory: Self.workingDirectory,
        model: chosenModel,
        contextText: contextText,
        permissions: AllowAllPermissions(),
        localTools: tools,
        toolContext: toolContext,
        history: history,
        allowedTools: toolNames,
        maxToolIterations: 16
      )

    #if os(macOS)
    case .local:
      guard let localClient = try local.makeClient(for: local.clientID) else {
        throw AgentError.agentReported("Selected coding agent is not ready.")
      }
      client = localClient
      let supportsMCP = client.capabilities.contains(.mcpServers)
      let activeTools = supportsMCP ? tools : []
      let server: LocalToolServerHandle?
      if !activeTools.isEmpty {
        server = try await LocalToolServer.shared.publish(tools: activeTools, for: threadID, context: toolContext)
        publishedLocalServer = true
      } else {
        server = nil
      }
      let permissions: any PermissionResolving = activeTools.isEmpty
        ? DenyAllPermissions()
        : FineTextAgentPermissions(threadID: threadID, allowedNames: Set(activeTools.map(\.name)))
      request = AgentSendRequest(
        threadID: threadID,
        prompt: prompt,
        attachments: attachments,
        workingDirectory: Self.workingDirectory,
        model: local.model,
        effort: local.effort,
        fastMode: local.fast,
        contextText: contextText,
        toolServer: server,
        permissions: permissions,
        localTools: activeTools,
        toolContext: toolContext,
        allowedTools: activeTools.map(\.name),
        disallowedTools: .claudeDefaultTools()
      )
    #endif
    }

    let turnID = request.turnID
    activeTurnCancel = {
      await client.cancel(turn: turnID)
    }

    defer {
      #if os(macOS)
      let shouldWithdraw = publishedLocalServer
      #endif
      Task {
        #if os(macOS)
        if shouldWithdraw {
          await LocalToolServer.shared.withdraw(threadID: threadID)
        }
        #endif
        await client.endSession(thread: threadID)
      }
    }

    var reducer = TranscriptReducer()

    for await event in client.send(request) {
      try Task.checkCancellation()
      _ = reducer.apply(event)
      // Tool rounds can start a new assistant message. Keep earlier text visible while streaming.
      if var assistant = reducer.messages.last(where: { $0.role == .assistant }) {
        assistant.blocks = reducer.messages.filter { $0.role == .assistant }.flatMap(\.blocks)
        #if os(macOS)
        streamingMessage = video?.renderTurn.submitted == true ? renderMessage(assistant) : assistant
        #else
        streamingMessage = assistant
        #endif
      }
      switch event {
      case .failed(let err):
        if err == .cancelled { throw CancellationError() }
        throw err
      case .turnEnded(let result) where !result.isBackgroundFollowUp:
        if result.isError {
          throw AgentError.agentReported("The agent ended with an error.")
        }
        return mergedAssistantMessage(from: reducer.messages)
      default:
        break
      }
    }

    try Task.checkCancellation()
    return mergedAssistantMessage(from: reducer.messages)
  }

  /// Combines any multi-part assistant messages emitted during tool rounds into one cohesive reply message.
  private func mergedAssistantMessage(from threadMessages: [AgentMessage]) -> AgentMessage {
    let assistantMessages = threadMessages.filter { $0.role == .assistant }
    let blocks = assistantMessages.flatMap(\.blocks)
    if blocks.isEmpty {
      return AgentMessage(
        role: .assistant,
        blocks: [.text(id: UUID(), pendingUICards.isEmpty && pendingChanges.isEmpty ? "Done." : "")]
      )
    }
    return AgentMessage(role: .assistant, blocks: blocks, isStreaming: false)
  }

  private func buildContextText(history: [AgentMessage]) -> String {
    #if os(macOS)
    var parts: [String] = [video?.instructions ?? StudioAgentTools.instructions]
    #else
    var parts: [String] = [StudioAgentTools.instructions, StudioAgentTools.mobileInstructions]
    #endif

    // Snapshot of current active workspace focus so the agent knows what the user is looking at.
    var focus: [String] = []
    // A video's tools return everything its chat needs.
    if isWorkspaceChat, let draft = studio.activeDraft {
      focus.append("Active draft: \"\(draft.displayTitle)\" (id: \(draft.id.uuidString), \(draft.references.count) references).")
    }
    if isWorkspaceChat, let flow = studio.selectedWorkflow {
      focus.append("Selected flow: \"\(flow.name)\" v\(flow.currentVersionNumber) (id: \(flow.id.uuidString)).")
    }
    if isWorkspaceChat {
      focus.append("Connected accounts: \(studio.accounts.count). Saved flows: \(studio.activeWorkflows.count). Drafts: \(studio.drafts.count).")
      parts.append("Current Workspace Context:\n" + focus.joined(separator: "\n"))
    }

    if !history.isEmpty {
      let recent = history.suffix(12).compactMap { msg -> String? in
        let plain = msg.plainText.trimmed
        guard !plain.isEmpty else { return nil }
        let label = msg.role == .user ? "User" : "Assistant"
        return "\(label): \(String(plain.prefix(600)))"
      }
      if !recent.isEmpty {
        parts.append("Recent Conversation:\n" + recent.joined(separator: "\n"))
      }
    }

    return parts.joined(separator: "\n\n")
  }

  private func keepChanges(for messageID: UUID) {
    if !pendingChanges.isEmpty { changesByMessageID[messageID] = pendingChanges }
    pendingChanges = []
  }

  /// Puts an unanswered prompt back in the composer.
  private func restorePrompt(_ prompt: String, attachments original: [AgentAttachment], requests: [DraftEditRequest]) {
    guard draft.isEmpty, attachments.isEmpty else { return }
    draft = prompt
    attachments = original
    if !requests.isEmpty { studio.agentQueue.insert(contentsOf: requests, at: 0) }
    if messages.last?.role == .user { messages.removeLast() }
  }

  private func finalizeCancelledTurn(originalPrompt: String, originalAttachments: [AgentAttachment], requests: [DraftEditRequest]) {
    let cards = pendingUICards
    pendingUICards = []
    if let partial = streamingMessage, !partial.blocks.isEmpty || !cards.isEmpty || !pendingChanges.isEmpty {
      var finished = partial
      finished.isStreaming = false
      if !cards.isEmpty { uiCardsByMessageID[finished.id] = cards }
      keepChanges(for: finished.id)
      messages.append(finished)
    } else {
      restorePrompt(originalPrompt, attachments: originalAttachments, requests: requests)
    }
  }

  private func finalizeFailedTurn(
    error: any Error,
    originalPrompt: String,
    originalAttachments: [AgentAttachment],
    requests: [DraftEditRequest]
  ) {
    pendingUICards = []
    if pendingChanges.isEmpty {
      restorePrompt(originalPrompt, attachments: originalAttachments, requests: requests)
    } else {
      // The draft already changed. Keep the diff so the user can check or undo it.
      var partial = streamingMessage ?? AgentMessage(role: .assistant)
      partial.isStreaming = false
      keepChanges(for: partial.id)
      messages.append(partial)
    }
    if let flowcyErr = error as? FlowcyError {
      if flowcyErr == .signedOut || flowcyErr == .sessionExpired || flowcyErr == .limitReached {
        sheet = .flowcy
      }
      self.error = flowcyErr.localizedDescription
    } else if let agentErr = error as? AgentError {
      self.error = agentErr.description
    } else {
      self.error = error.localizedDescription
    }
  }

  // MARK: - Sessions

  private struct PersistedChat: Codable {
    var messages: [PersistedMessage]
    var uiCards: [String: [AgentUICard]]
    /// Missing in chats saved before sessions.
    var changes: [String: [DraftChange]]?
  }

  private struct PersistedMessage: Codable {
    var id: UUID
    var role: String
    var text: String
    var timestamp: Date
    var blocks: [PersistedBlock]?

    init(_ message: AgentMessage) {
      id = message.id
      role = message.role.rawValue
      text = message.plainText
      timestamp = message.timestamp
      blocks = message.blocks.compactMap { block in
        switch block {
        case .text(_, let text): .text(text)
        case .thinking: nil
        case .toolCall(let call): .tool(id: call.id, name: call.name, input: call.input, result: call.result, isError: call.isError)
        }
      }
    }

    var message: AgentMessage {
      let restored: [AgentBlock] = blocks.map { $0.map { block in
        switch block {
        case .text(let text):
          return .text(id: UUID(), text)
        case .tool(let id, let name, let input, let result, let isError):
          // A call cut short by Stop never finishes. Don't restore it as running.
          return .toolCall(AgentToolCall(id: id, name: name, input: input, result: result ?? "Stopped",
                                         isError: isError || result == nil, hasCompleteInput: true))
        }
      } } ?? (text.isEmpty ? [] : [.text(id: UUID(), text)])
      return AgentMessage(id: id, role: AgentRole(rawValue: role) ?? .assistant, blocks: restored, timestamp: timestamp)
    }
  }

  private enum PersistedBlock: Codable {
    case text(String)
    case tool(id: String, name: String, input: [String: JSONValue], result: String?, isError: Bool)
  }

  /// Saved conversations, newest first. Video chats belong to their video and aren't listed.
  private(set) var sessions: [AgentChatSession] = []
  private(set) var sessionID: UUID?

  /// The current conversation stays in the list.
  func startNewSession() {
    guard !busy else { return }
    reset()
    sessionID = nil
  }

  func open(_ session: AgentChatSession) {
    guard !busy, session.id != sessionID else { return }
    do {
      let saved = try JSONDecoder().decode(PersistedChat.self, from: session.transcript)
      reset()
      show(saved)
      sessionID = session.id
    } catch {
      self.error = "This chat couldn’t be opened. \(error.localizedDescription)"
    }
  }

  func delete(_ session: AgentChatSession) {
    guard !busy else { return }
    let id = session.id
    studio.context.delete(session)
    do {
      try studio.context.save()
      if id == sessionID { startNewSession() }
      loadSessions()
      studio.showOverlay("Chat deleted", symbol: "trash")
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func loadSessions() {
    sessions = (try? studio.context.fetch(FetchDescriptor<AgentChatSession>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]))) ?? []
  }

  private func reset() {
    stop()
    messages = []
    streamingMessage = nil
    uiCardsByMessageID = [:]
    changesByMessageID = [:]
    pendingUICards = []
    pendingChanges = []
    presentedDialogUI = nil
    pendingQuestion = nil
    error = nil
  }

  private func show(_ saved: PersistedChat) {
    func keyed<Value>(_ values: [String: Value]) -> [UUID: Value] {
      Dictionary(values.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } }, uniquingKeysWith: { $1 })
    }
    messages = saved.messages.map(\.message)
    uiCardsByMessageID = keyed(saved.uiCards)
    changesByMessageID = keyed(saved.changes ?? [:])
  }

  private func persistChat() {
    guard isWorkspaceChat, let first = messages.first(where: { $0.role == .user }) else { return }
    func keyed<Value>(_ values: [UUID: Value]) -> [String: Value] {
      Dictionary(uniqueKeysWithValues: values.map { ($0.key.uuidString, $0.value) })
    }
    let payload = PersistedChat(messages: messages.map(PersistedMessage.init), uiCards: keyed(uiCardsByMessageID),
                                changes: keyed(changesByMessageID))
    do {
      let data = try JSONEncoder().encode(payload)
      let session: AgentChatSession
      if let saved = sessions.first(where: { $0.id == sessionID }) {
        session = saved
      } else {
        session = AgentChatSession()
        session.createdAt = first.timestamp
        studio.context.insert(session)
      }
      let line = first.plainText.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Chat"
      session.title = String(line.prefix(80))
      session.preview = String((messages.last { !$0.plainText.trimmed.isEmpty }?.plainText ?? "").trimmed.prefix(160))
      session.transcript = data
      session.updatedAt = messages.last?.timestamp ?? .now
      try studio.context.save()
      sessionID = session.id
      loadSessions()
    } catch {
      studio.showOverlay("This chat couldn’t be saved. \(error.localizedDescription)", symbol: "exclamationmark.triangle", isError: true)
    }
  }

  /// Reopens the last conversation. The single chat kept by earlier versions becomes the first session.
  private func restoreLastSession() {
    guard isWorkspaceChat else { return }
    loadSessions()
    if FineTextSession.current == .normal, let data = try? Data(contentsOf: legacyChatURL),
       let saved = try? JSONDecoder().decode(PersistedChat.self, from: data), !saved.messages.isEmpty {
      show(saved)
      persistChat()
      if sessionID != nil { try? FileManager.default.removeItem(at: legacyChatURL) }
      return
    }
    if let latest = sessions.first { open(latest) }
  }

  // MARK: - Preview / Verification Transcript

  #if DEBUG
  func seedPreviewTranscript(includeQuestion: Bool = true) {
    let spec = AgentUISpec(
      root: "root",
      elements: [
        "root": AgentUIElement(type: .stack, props: ["direction": .string("vertical"), "gap": .string("medium")], children: ["stats", "chart", "steps", "callout"]),
        "stats": AgentUIElement(type: .grid, props: ["columns": .number(3)], children: ["s1", "s2", "s3"]),
        "s1": AgentUIElement(type: .stat, props: ["label": .string("Active Flows"), "value": .number(Double(max(3, studio.activeWorkflows.count))), "tone": .string("accent")]),
        "s2": AgentUIElement(type: .stat, props: ["label": .string("Ready Posts"), "value": .number(3), "tone": .string("positive")]),
        "s3": AgentUIElement(type: .stat, props: ["label": .string("Connected Accounts"), "value": .number(Double(max(2, studio.accounts.count))), "tone": .string("default")]),
        "chart": AgentUIElement(type: .barChart, props: [
          "title": .string("Platform Reach Score"),
          "format": .string("percent"),
          "items": .array([
            .object(["label": .string("X · Launch Thread"), "value": .number(0.84), "tone": .string("accent")]),
            .object(["label": .string("LinkedIn · Product Story"), "value": .number(0.71), "tone": .string("positive")]),
            .object(["label": .string("YouTube · Short Script"), "value": .number(0.62), "tone": .string("warning")]),
          ]),
        ]),
        "steps": AgentUIElement(type: .steps, props: [
          "items": .array([
            .object(["title": .string("Create “Product Launch” flow"), "detail": .string("Shared fact-check → Split to X, LinkedIn, YouTube"), "status": .string("done")]),
            .object(["title": .string("Prepare platform compositions"), "detail": .string("3 captions tailored to platform limits"), "status": .string("done")]),
            .object(["title": .string("Confirm & publish"), "detail": .string("Awaiting your confirmation before publishing"), "status": .string("active")]),
          ]),
        ]),
        "callout": AgentUIElement(type: .callout, props: [
          "title": .string("Publish confirmation ready"),
          "text": .string("Review the target accounts and click Publish when you're ready to go live."),
          "tone": .string("tip"),
        ]),
      ]
    )
    let card = AgentUICard(
      title: "Launch Flow Overview",
      summary: "Summary of active flows, ready posts, and next steps.",
      presentation: .inline,
      spec: spec
    )

    let tool1 = AgentToolCall(
      id: "call-1",
      name: "create_flow",
      input: ["name": .string("Product Launch"), "platforms": .array([.string("x"), .string("linkedin"), .string("youtube")])],
      result: "{\"created\":true,\"name\":\"Product Launch\"}",
      isError: false,
      hasCompleteInput: true
    )
    let tool2 = AgentToolCall(
      id: "call-2",
      name: "show_ui",
      input: ["title": .string("Launch Flow Overview"), "presentation": .string("inline"),
              "spec": (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(spec))) ?? .null],
      result: "{\"rendered\":true}",
      isError: false,
      hasCompleteInput: true
    )
    let tool3 = AgentToolCall(
      id: "call-3",
      name: "mcp__rxagent-tools__ask_user",
      input: ["header": .string("Platforms"), "question": .string("Which platforms should the launch flow post to?"),
              "options": .array([.string("X, LinkedIn and YouTube"), .string("X only")])],
      result: "{\"answered\":true,\"responses\":[{\"question\":\"\",\"answers\":[\"X, LinkedIn and YouTube\"]}]}",
      isError: false,
      hasCompleteInput: true
    )

    let reply = AgentMessage(
      role: .assistant,
      blocks: [
        .toolCall(tool3),
        .toolCall(tool1),
        .toolCall(tool2),
        .text(id: UUID(), "I created the **Product Launch** flow and prepared your workspace overview above."),
      ]
    )

    messages = [
      .text("Create a multi-platform launch flow for X, LinkedIn, and YouTube and show me a status overview.", role: .user),
      reply,
    ]
    uiCardsByMessageID = [reply.id: [card]]
    changesByMessageID = [:]
    if let active = studio.activeDraft, let line = active.originalText.components(separatedBy: .newlines).first(where: { $0.count > 60 }) {
      let revised = active.originalText.replacingOccurrences(of: line, with: "Today we’re launching a faster way to **write once and publish everywhere** with *reusable* FineText flows.")
      let source = DraftReference(title: "FineText release notes", url: "https://finetext.app/notes", quote: "Flows reuse one draft for every platform.")
      changesByMessageID[reply.id] = [DraftChange(draftID: active.id, draftTitle: active.displayTitle, note: "Tightened the opening.",
                                                  before: active.originalText, after: revised, version: 2, references: [source])]
      studio.agentQueue = [
        DraftEditRequest(draftID: active.id, draftTitle: active.displayTitle, passage: "Review every post before publishing", action: .findReferences),
        DraftEditRequest(draftID: active.id, draftTitle: active.displayTitle, passage: "One draft, tailored for every channel.", action: .rewrite),
      ]
    }

    if includeQuestion {
      pendingQuestion = AgentQuestionPrompt(questions: [
        AgentQuestionItem(
          header: "Next Action",
          question: "Would you like to publish these posts now or connect another social account first?",
          options: [
            AgentQuestionOption(label: "Review & Publish (Recommended)", description: "Open the Publish Confirmation sheet to approve each post"),
            AgentQuestionOption(label: "Connect an Account", description: "Authorize a new X, LinkedIn, or YouTube account via OAuth"),
            AgentQuestionOption(label: "Keep Editing Drafts", description: "Stay in draft mode and refine captions first"),
          ],
          allowMultiple: false
        ),
      ])
    }
  }
  #endif
}
