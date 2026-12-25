import AppKit
import Foundation
import SwiftData

/// References, versions, diffs, and the flow steps that let a flow improve a draft.
enum DraftImprovementTests {
  /// Rewrites append a mark, and checks accept the text once it has enough of them.
  private actor Writer: WorkflowStepExecutor {
    var rewrites: [(input: String, feedback: String?)] = []
    var goalMarks = Int.max
    var stopsChanging = false
    var failsCheck = false
    func configure(goalMarks: Int = .max, stopsChanging: Bool = false, failsCheck: Bool = false) {
      rewrites = []
      self.goalMarks = goalMarks
      self.stopsChanging = stopsChanging
      self.failsCheck = failsCheck
    }

    func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
      switch input.step.kind {
      case .rewrite:
        rewrites.append((input.upstreamText, input.loopFeedback))
        return StepExecutionOutput(text: stopsChanging && rewrites.count > 1 ? input.upstreamText : input.upstreamText + "+")
      case .loop:
        if failsCheck { failsCheck = false; throw CheckError("Model offline") }
        let met = input.upstreamText.filter { $0 == "+" }.count >= goalMarks
        return LoopCheck.output(from: #"Sure: {"met": \#(met), "feedback": "Add \#(rewrites.count)"}"#, for: input)
      default:
        return StepExecutionOutput(text: input.upstreamText)
      }
    }

    func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput { try await execute(input) }
  }

  @MainActor static func run(in directory: URL) async throws {
    try references()
    try await checkReferences()
    diffs()
    try edits()
    let url = directory.appending(path: "improvement.store")
    let store = StudioPersistence.makeContainer(url: url)
    precondition(store.health.isPersistent)
    let context = store.container.mainContext
    try versions(in: context)
    try await loops(in: context)
    try await draftTargets(in: context)
    validation()
    editorLinks()

    let session = AgentChatSession()
    session.title = "Saved chat"
    context.insert(session)
    try context.save()
    let reopened = StudioPersistence.makeContainer(url: url)
    precondition(reopened.health.isPersistent)
    let chats = try reopened.container.mainContext.fetch(FetchDescriptor<AgentChatSession>())
    let versionCount = try reopened.container.mainContext.fetchCount(FetchDescriptor<DraftVersion>())
    precondition(chats.map(\.title) == ["Saved chat"] && versionCount > 0)
    print("Draft improvement tests passed.")
  }

  @MainActor private static func references() throws {
    let draft = ContentDraft(title: "Refs", originalText: "Cats sleep a lot. Cats purr.")
    let web = draft.saveReference(DraftReference(title: "Sleep", url: "https://example.com/cats_(sleep)"))
    precondition(web.linkTarget == "https://example.com/cats_%28sleep%29")
    precondition(draft.reference(forLink: web.linkTarget)?.id == web.id)
    precondition(draft.reference(forLink: "https://example.com/ordinary") == nil)
    draft.originalText = DraftReferenceLinks.linking("Cats", to: web.linkTarget, in: draft.originalText)!
    draft.originalText = DraftReferenceLinks.linking("Cats", to: web.linkTarget, in: draft.originalText)!
    precondition(draft.linkCount(to: web) == 2, draft.originalText)
    precondition(DraftReferenceLinks.linking("Cats", to: web.linkTarget, in: draft.originalText) == nil)
    precondition(DraftReferenceLinks.linking("Dogs", to: web.linkTarget, in: draft.originalText) == nil)

    // The same page is stored once. A new address moves the links.
    precondition(draft.saveReference(DraftReference(title: "Again", url: web.url)).id == web.id && draft.references.count == 1)
    var moved = web
    moved.url = "https://example.com/new"
    draft.saveReference(moved)
    precondition(draft.linkCount(to: draft.references[0]) == 2 && !draft.originalText.contains("sleep%29"))

    // A source without a page never leaves the draft.
    let book = draft.saveReference(DraftReference(title: "Cat book", url: "not a page", quote: "They purr"))
    precondition(draft.reference(forLink: book.linkTarget)?.id == book.id)
    precondition(book.webURL == nil && DraftReferenceLinks.referenceID(from: book.linkTarget) == book.id)
    draft.originalText = DraftReferenceLinks.linking("purr", to: book.linkTarget, in: draft.originalText)!
    precondition(draft.originalText.contains("finetext-ref:") && !draft.textMarkdown.contains("finetext-ref"))
    precondition(!draft.exportMarkdown().contains("finetext-ref") && draft.exportMarkdown().contains("Cat book"))
    let rewritten = "Loud cats purr daily."
    let restored = DraftReferenceLinks.restoring(from: draft.originalText, in: rewritten)
    precondition(restored == "Loud cats [purr](\(book.linkTarget)) daily.", restored)

    draft.removeReference(book.id)
    precondition(draft.reference(forLink: book.linkTarget) == nil)
    draft.removeReference(moved.id)
    precondition(draft.references.isEmpty && draft.originalText == "Cats sleep a lot. Cats purr.")
    for unsafe in ["javascript:alert(1)", "file:///etc/passwd", ""] { precondition(DraftReference.webLink(unsafe) == nil, unsafe) }
  }

  private static func checkReferences() async throws {
    let page = DraftReference(title: "Sleep survey", url: "https://example.org/study",
                              quote: "twelve hours", note: "Private note")
    let book = DraftReference(title: "A cat diary", quote: "They purr")
    let text = "🐈 Cats [sleep](\(page.linkTarget)) a lot. They [purr](\(book.linkTarget)).\n[Other](https://example.org/other)"
    let draftID = UUID()
    let model = ModelRef(providerID: UUID(), modelID: "test")
    let single = ResearchService.referenceChecks(for: [page], draftID: draftID, markdown: text, model: model)
    precondition(single.count == 1 && single[0].step.modelRef == model && single[0].draftID == draftID)
    let claim = single[0].upstreamText
    precondition(claim.contains("Cats sleep a lot") && claim.contains(page.quote), claim)
    precondition(!claim.contains("purr") && !claim.contains("Private") && !claim.contains("Other"), claim)
    let evidence = EvidenceClient(search: { _ in preconditionFailure("Web references check only the saved URL") },
                                  page: { url in
      precondition(url == page.webURL)
      return WritingSource(title: page.title, url: url, passage: "They sleep twelve hours.")
    })
    let (_, findings) = try await ResearchService.check(single[0], client: evidence) { @Sendable _ in
      #"[{"claim":"Cats sleep a lot","status":"supported","reason":"Matches","source":0,"quote":"twelve hours"}]"#
    }
    precondition(findings.count == 1 && findings[0].status == .supported && findings[0].sourceURL == page.url)

    let extras = (1...6).map { DraftReference(title: "Unlinked \($0)", url: "https://example.org/\($0)") }
    let all = ResearchService.referenceChecks(for: [page, book] + extras, draftID: draftID, markdown: text, model: nil)
    precondition(all.count == 8 && all.last!.referencePages == [extras.last!.webURL!])
    precondition(all[1].upstreamText.contains("They purr") && !all[1].upstreamText.contains("finetext-ref:"))
    precondition(all[2].upstreamText.contains("Unlinked 1") && !all[2].upstreamText.contains("sleep"))
    let (_, offline) = try await ResearchService.check(all[1], client: .signedOut) { @Sendable _ in
      preconditionFailure("No search without sign-in")
    }
    precondition(offline.first?.status == .sourceUnavailable)
    let lookup = EvidenceClient(search: { query in
      precondition(query == book.title)
      return [WritingSource(title: book.title, url: page.webURL!, passage: book.quote)]
    }, page: { _ in preconditionFailure("Never read unrelated draft links") })
    let (_, named) = try await ResearchService.check(all[1], client: lookup) { @Sendable prompt in
      if prompt.hasPrefix("Plan") { return #"["A cat diary"]"# }
      return #"[{"claim":"They purr","status":"supported","reason":"Matches","source":0,"quote":"They purr"}]"#
    }
    precondition(named.first?.sourceTitle == book.title)
  }

  private static func diffs() {
    func text(_ diff: TextDiff, without kind: TextDiff.Kind) -> [String] {
      diff.rows.compactMap { row in
        guard case .text(let spans) = row.content else { return nil }
        let kept = spans.filter { $0.kind != kind }.map(\.text).joined()
        return kept.isEmpty ? nil : kept
      }
    }
    let old = "One stays.\n\nThe quick brown fox jumps over it.\n\nThree stays.\n\nFour stays."
    let new = "One stays.\n\nThe slow brown fox leaps over it.\n\nThree stays.\n\nFour stays.\n\nFive is new."
    let full = TextDiff(from: old, to: new, context: 100)
    precondition(text(full, without: .added) == old.components(separatedBy: "\n\n"), "\(full.rows)")
    precondition(text(full, without: .removed) == new.components(separatedBy: "\n\n"), "\(full.rows)")
    precondition(full.removedWords == 2 && full.addedWords == 5, "\(full.addedWords) \(full.removedWords)")
    let short = TextDiff(from: old, to: new, context: 0)
    precondition(short.rows.filter(\.isChanged).count == 2 && short.rows.count == 4)
    precondition(TextDiff(from: old, to: old).rows.isEmpty && TextDiff(from: "", to: "").rows.isEmpty)
    let chinese = TextDiff(from: "我喜欢猫和狗", to: "我喜欢猫和鸟")
    precondition(text(chinese, without: .added) == ["我喜欢猫和狗"] && chinese.rows.count == 1)
    precondition(text(TextDiff(from: "a", to: "", context: .max / 2), without: .added) == ["a"])
  }

  private static func edits() throws {
    func fails(_ edits: [DraftEdit]) -> Bool { (try? DraftEdit.apply(edits, to: "a b a")) == nil }
    let edited = try DraftEdit.apply([.init(find: "a", replace: "c", occurrence: 2), .init(find: "b", replace: "d")], to: "a b a")
    precondition(edited == "a d c")
    precondition(fails([]) && fails([.init(find: "a", replace: "c")]) && fails([.init(find: "x", replace: "c")]))
    precondition(fails([.init(find: "a", replace: "c", occurrence: 3)]) && fails([.init(find: "", replace: "c")]))
    let request = DraftEditRequest(draftID: UUID(), draftTitle: "Post", passage: "Hello", action: .custom, instructions: "Be brief")
    let prompt = DraftEditRequest.prompt(for: [request], message: "Thanks")
    precondition([request.draftID.uuidString, "Be brief", "<passage>\nHello\n</passage>", "Thanks"].allSatisfy(prompt.contains))
    precondition(DraftEditRequest.prompt(for: [], message: "Thanks") == "Thanks")
  }

  @MainActor private static func versions(in context: ModelContext) throws {
    let draft = ContentDraft(title: "History", originalText: "First")
    context.insert(draft)
    precondition(draft.revise(text: "First", source: .agent, in: context) == nil)
    draft.revise(text: "Second", source: .agent, note: "Tightened", in: context)
    draft.originalText = "Second, edited by hand"
    draft.revise(text: "Third", source: .flow, in: context)
    try context.save()
    let saved = draft.versions(in: context)
    precondition(saved.map(\.number) == [4, 3, 2, 1])
    precondition(saved.reversed().map(\.text) == ["First", "Second", "Second, edited by hand", "Third"])
    precondition(saved.reversed().map(\.source) == [.user, .agent, .user, .flow])
    draft.deleteVersions(in: context)
    try context.save()
    precondition(draft.versions(in: context).isEmpty)
  }

  private static func flow(goal: String? = nil, passes: Int = 3, target: DraftUpdateTarget? = nil) -> [WorkflowStepDefinition] {
    let source = WorkflowStepDefinition(kind: .originalText)
    let rewrite = WorkflowStepDefinition(kind: .rewrite, orderIndex: 1)
    var update = WorkflowStepDefinition(kind: .updateDraft, orderIndex: 2)
    update.draftTarget = target
    var loop = WorkflowStepDefinition(kind: .loop, orderIndex: 3)
    loop.loopStartID = rewrite.id
    loop.loopLimit = passes
    loop.loopGoal = goal
    return [source, rewrite, update, loop]
  }

  @MainActor private static func loops(in context: ModelContext) async throws {
    let writer = Writer()
    let engine = WorkflowExecutionEngine(context: context, executor: writer)
    func start(_ steps: [WorkflowStepDefinition]) async throws -> (ContentDraft, WorkflowRun) {
      let draft = ContentDraft(title: "Loop", originalText: "Text", enabledPlatforms: [])
      context.insert(draft)
      let run = try engine.createRun(for: draft, workflow: nil, baseSteps: steps)
      try await engine.execute(run: run, originalText: run.sourceText(for: draft), storageHealth: .persistent)
      return (draft, run)
    }

    // Every pass starts from the last one, and each one is a version of the draft.
    var steps = flow()
    var (draft, run) = try await start(steps)
    precondition(run.status == .completed && draft.originalText == "Text+++", draft.originalText)
    precondition(run.result(for: steps[3].id)?.outputText == "Text+++")
    var rewrites = await writer.rewrites
    precondition(rewrites.map(\.input) == ["Text", "Text+", "Text++"])
    precondition(draft.versions(in: context).reversed().map(\.text) == ["Text", "Text+", "Text++", "Text+++"])
    precondition(run.result(for: steps[3].id)?.loopProgress?.passes.map(\.text) == ["Text+", "Text++", "Text+++"])

    // Resuming a finished run must not take its own result for a new source.
    precondition(run.sourceText(for: draft) == "Text")
    try await engine.execute(run: run, originalText: run.sourceText(for: draft), storageHealth: .persistent)
    rewrites = await writer.rewrites
    precondition(rewrites.count == 3 && draft.originalText == "Text+++")
    draft.originalText = "Fresh"
    precondition(run.sourceText(for: draft) == "Fresh")
    try await engine.execute(run: run, originalText: run.sourceText(for: draft), storageHealth: .persistent)
    precondition(engine.outputConflict?.stepID == steps[1].id && draft.originalText == "Fresh")
    try await engine.execute(run: run, originalText: run.sourceText(for: draft), storageHealth: .persistent, scope: .step(steps[1].id))
    precondition(draft.originalText == "Fresh+++", draft.originalText)

    // The goal ends the loop early, and its feedback reaches the next pass.
    await writer.configure(goalMarks: 2)
    steps = flow(goal: "Two marks", passes: 6)
    (draft, run) = try await start(steps)
    precondition(draft.originalText == "Text++" && run.status == .completed)
    rewrites = await writer.rewrites
    precondition(rewrites.map(\.feedback) == [nil, "Add 1"])
    precondition(run.result(for: steps[3].id)?.loopProgress?.outcome == "Met the goal after 2 passes.")

    // A pass that changes nothing ends it too.
    await writer.configure(stopsChanging: true)
    steps = flow(passes: 9)
    (draft, run) = try await start(steps)
    rewrites = await writer.rewrites
    precondition(rewrites.count == 2 && draft.originalText == "Text+")

    // A failed check is retried without repeating the writing.
    await writer.configure(goalMarks: 1, failsCheck: true)
    steps = flow(goal: "One mark")
    (draft, run) = try await start(steps)
    precondition(run.status == .failed && run.result(for: steps[3].id)?.state == .failed)
    try await engine.execute(run: run, originalText: run.sourceText(for: draft), storageHealth: .persistent, scope: .failedOnly)
    precondition(run.status == .completed && draft.originalText == "Text+")
    rewrites = await writer.rewrites
    precondition(rewrites.count == 1)

    // Rerunning a repeated step starts the loop over from the source.
    await writer.configure()
    try await engine.execute(run: run, originalText: run.sourceText(for: draft), storageHealth: .persistent, scope: .step(steps[1].id))
    rewrites = await writer.rewrites
    precondition(rewrites.map(\.input) == ["Text", "Text+", "Text++"])
    precondition(draft.originalText == "Text+++", draft.originalText)

    let garbled = LoopCheck.output(from: "Needs work", for: StepExecutionInput(
      runID: run.id, draftID: draft.id, draftTitle: "", originalText: "", upstreamText: "Kept", step: steps[3],
      upstreamReferences: [], upstreamMediaIDs: [], existingFilmID: nil, existingItemID: nil, existingJobID: nil))
    precondition(garbled.loopFinished == false && garbled.loopFeedback == "Needs work" && garbled.text == "Kept")
  }

  @MainActor private static func draftTargets(in context: ModelContext) async throws {
    let writer = Writer()
    let engine = WorkflowExecutionEngine(context: context, executor: writer)
    let draft = ContentDraft(title: "Input", originalText: "Text", enabledPlatforms: [])
    let other = ContentDraft(title: "Other", originalText: "Old", enabledPlatforms: [])
    context.insert(draft)
    context.insert(other)

    func execute(_ steps: [WorkflowStepDefinition]) async throws -> WorkflowRun {
      let run = try engine.createRun(for: draft, workflow: nil, baseSteps: steps)
      try await engine.execute(run: run, originalText: run.sourceText(for: draft), storageHealth: .persistent)
      return run
    }

    // A loop updates the one draft it created.
    var steps = flow(target: .new)
    steps[2].newDraftTitle = "Improved"
    let before = try context.fetchCount(FetchDescriptor<ContentDraft>())
    let run = try await execute(steps)
    let created = try context.fetch(FetchDescriptor<ContentDraft>()).filter { $0.sourceRunID == run.id }
    precondition(created.map(\.title) == ["Improved"] && created[0].originalText == "Text+++")
    let after = try context.fetchCount(FetchDescriptor<ContentDraft>())
    precondition(after == before + 1 && draft.originalText == "Text")

    steps = flow(passes: 2, target: .existing)
    steps[2].targetDraftID = other.id
    _ = try await execute(steps)
    precondition(other.originalText == "Text++" && draft.originalText == "Text")
    precondition(other.versions(in: context).last?.text == "Old")

    steps[2].targetDraftID = UUID()
    let missing = try await execute(steps)
    precondition(missing.status == .failed && missing.result(for: steps[2].id)?.state == .failed)
  }

  private static func validation() {
    func error(_ steps: [WorkflowStepDefinition]) -> WorkflowValidationError? {
      do { _ = try WorkflowGraphValidator.topologicalOrder(steps: steps, edges: WorkflowGraphBuilder.deriveEdges(from: steps)); return nil }
      catch { return error as? WorkflowValidationError }
    }
    let valid = flow()
    precondition(error(valid) == nil)
    for passes in [1, 11] {
      var steps = valid
      steps[3].loopLimit = passes
      precondition(error(steps) == .invalidLoop)
    }
    var steps = valid
    steps[3].loopStartID = steps[0].id
    precondition(error(steps) == .invalidLoop)
    // Paid media never repeats.
    steps = valid
    steps[2] = WorkflowStepDefinition(kind: .generateImage, orderIndex: 2)
    precondition(error(steps) == .invalidLoop)
    steps = valid
    steps[2].draftTarget = .existing
    precondition(error(steps) == .missingDraftTarget)

    // Copies loop over their own steps.
    let copy = try! Workflow(name: "Flow").duplicate(named: "Copy", steps: valid).currentVersion!.steps
    precondition(copy[3].loopStartID == copy[1].id && copy[1].id != valid[1].id && error(copy) == nil)
  }

  /// Internal reference links survive the rich editor.
  @MainActor private static func editorLinks() {
    let markdown = "Cats [purr](finetext-ref:\(UUID().uuidString)) and [sleep](https://example.com/a)."
    let edited = DraftMarkdown.markdown(from: DraftMarkdown.attributedString(fromMarkdown: markdown))
    precondition(edited == markdown, edited)
  }
}
