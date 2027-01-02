import AppKit
import RxAgentSDK

/// Keep the SDK thread alive between sheet presentations, including unsent steering text.
@MainActor @Observable final class DraftResearchSession {
  let job: DraftResearchJob
  let agent: Agent
  var draft = ""

  init(job: DraftResearchJob, studio: StudioController) {
    self.job = job
    agent = Agent(clients: [ResearchClient(job: job, studio: studio)])
  }
}

/// The SDK owns the conversation. FineText supplies the same search and writing
/// providers as the editor, without opening a second agent or granting tools.
@MainActor private final class ResearchClient: AgentClient {
  nonisolated let id: AgentClientID = "finetext-research"
  nonisolated let displayName = "Research"
  nonisolated let provider: AgentProvider = .openAICompatible
  nonisolated let capabilities: AgentCapabilities = [.steering]
  private weak var studio: StudioController?
  private let job: DraftResearchJob
  private var events: AsyncStream<AgentEvent>.Continuation?
  private var turnID: UUID?
  private var pendingSearch: String?

  init(job: DraftResearchJob, studio: StudioController) {
    self.job = job
    self.studio = studio
  }

  nonisolated func send(_ request: AgentSendRequest) -> AsyncStream<AgentEvent> {
    AsyncStream { stream in
      Task { @MainActor in
        guard job.running else { stream.finish(); return }
        events = stream
        turnID = request.turnID
        start(request.prompt)
      }
    }
  }

  func steer(turn: UUID, prompt: String, attachments: [AgentAttachment]) async -> Bool {
    guard turnID == turn, job.running, events != nil else { return false }
    if let pendingSearch {
      events?.yield(.toolCallResult(id: pendingSearch, content: "Search redirected", isError: false))
    }
    start(prompt)
    return true
  }

  func cancel(turn: UUID) async {
    guard turnID == turn, job.running else { return }
    events?.finish()
    events = nil
    studio?.stopResearch(job)
  }

  private func start(_ instruction: String) {
    guard let events, let studio else { self.events?.finish(); return }
    let searchID = UUID().uuidString
    pendingSearch = searchID
    job.onSources = { [weak self] sources in
      self?.pendingSearch = nil
      let summary = sources.map { "\($0.title) · \($0.url.absoluteString)" }.joined(separator: "\n")
      events.yield(.toolCallResult(id: searchID, content: summary, isError: false))
    }
    job.onText = { delta in events.yield(.textDelta(delta)) }
    studio.steerResearch(job, instruction: instruction) { [weak self] in
      if let pendingSearch = self?.pendingSearch {
        events.yield(.toolCallResult(id: pendingSearch, content: "Search failed", isError: true))
      }
      events.yield(.turnEnded(TurnResult()))
      events.finish()
      self?.events = nil
    }
    events.yield(.messageStarted(role: .assistant, id: searchID))
    events.yield(.toolCallStarted(id: searchID, name: "WebSearch"))
    events.yield(.toolCallInput(id: searchID, input: ["query": .string(job.rounds.last?.query ?? instruction)]))
  }
}

extension StudioController {
  func submitResearch(for draft: ContentDraft, request: DraftResearchRequest, controller: RichDraftEditorController,
                      question: String, model: ModelRef?) {
    guard let editor = controller.textView, request.revision == controller.revision,
          NSMaxRange(request.range) <= editor.string.utf16.count else {
      showOverlay("The draft changed. Select the passage again.", symbol: "exclamationmark.triangle", isError: true)
      return
    }
    let job = DraftResearchJob(draftID: draft.id, editor: editor, range: request.range, model: model)
    let session = DraftResearchSession(job: job, studio: self)
    researchSessions.append(session)
    session.agent.send(question)
  }

  func stopResearch(_ job: DraftResearchJob) {
    job.stop("Research stopped")
    researchSessions.removeAll { $0.job === job }
  }

  fileprivate func steerResearch(_ job: DraftResearchJob, instruction: String, finished: @escaping () -> Void) {
    guard draftResearchJobs.contains(where: { $0 === job }) else { return }
    let demo = FineTextSession.current == .demo
    job.send(instruction, evidence: demo ? Self.sampleSearch : evidence) { [workspace] prompt, stream in
      if demo { return try await Self.sampleResearch(steered: job.rounds.count > 1, stream) }
      return try await Self.runTextGeneration(workspace: workspace, prompt: prompt, modelRef: job.model, onText: stream).text
    } finish: { [weak self] result in
      defer { finished() }
      guard let self else { return }
      defer { researchSessions.removeAll { $0.job === job } }
      guard let draft = drafts.first(where: { $0.id == job.draftID }) else { job.stop("Draft deleted"); return }
      switch result {
      case .failure(let error):
        job.stop(error.localizedDescription)
        showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
      case .success(let answer):
        job.storeSources(in: draft)
        if applyResearch(answer, job: job, draft: draft) {
          job.stop("Research complete")
          saveDraft(draft, successMessage: "Research added to draft")
        } else {
          job.stop("The passage changed. Sources saved, text left intact.")
          saveDraft(draft, successMessage: job.status)
        }
      }
    }
  }

  private func applyResearch(_ answer: String, job: DraftResearchJob, draft: ContentDraft) -> Bool {
    if let view = job.anchor.editor, view.window != nil {
      guard let storage = view.textStorage, DraftEditorDocument(storage).markdown == draft.originalText else { return false }
      return job.apply(answer, in: view)
    }
    let view = RichDraftTextView(frame: .zero)
    guard let storage = view.textStorage else { return false }
    let original = DraftEditorDocument(markdown: draft.originalText, images: draft.inlineImages)
    storage.setAttributedString(original.render())
    guard DraftEditorDocument(storage).markdown == original.markdown else { return false }
    attachDraftJobs(to: view, draftID: draft.id)
    guard job.apply(answer, in: view) else { return false }
    draft.revise(text: DraftEditorDocument(storage).markdown, source: .agent, note: "Research", in: context)
    return true
  }

  func attachDraftJobs(to editor: RichDraftTextView, draftID: UUID) {
    for job in draftMediaJobs where job.draftID == draftID { job.anchor.attach(editor) }
    for job in draftResearchJobs where job.draftID == draftID { job.anchor.attach(editor) }
  }

  // The disposable demo never sends a draft, a query or a paid generation request.
  private static let sampleSearch = EvidenceClient(search: { _ in
    try await Task.sleep(for: .seconds(2))
    return [WritingSource(title: "Moon Facts", url: URL(string: "https://science.nasa.gov/moon/facts/")!,
                          passage: "The Moon rotates once during each orbit of Earth."),
            WritingSource(title: "Moon Phases", url: URL(string: "https://science.nasa.gov/moon/moon-phases/")!,
                          passage: "The Sun illuminates half of the Moon at a time.")]
  })

  private static func sampleResearch(steered: Bool, _ stream: @MainActor (String) -> Void) async throws -> String {
    let sample = steered
      ? "The Moon spins once per orbit, keeping the same side facing Earth."
      : "We see the same side of the Moon because it turns once on its axis during each orbit of Earth. As the Moon travels around us, we see different portions of its sunlit half. That changing view gives us the lunar phases. Even at new moon, the far side is lit up by the Sun. The phrase ‘dark side’ can be misleading, since both sides experience day and night."
    for word in sample.split(separator: " ") {
      try await Task.sleep(for: .milliseconds(390))
      stream(String(word) + " ")
    }
    return sample
  }
}
