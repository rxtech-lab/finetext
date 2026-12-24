import Foundation
import SwiftData

enum GenerationNoticeTests {
  @MainActor final class Executor: WorkflowStepExecutor {
    var failing: UUID?
    var hold: CheckedContinuation<Void, Never>?
    var holds = false

    func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
      if input.step.id == failing { throw CocoaError(.fileNoSuchFile) }
      if holds { await withCheckedContinuation { hold = $0 } }
      return StepExecutionOutput(text: "Done")
    }

    func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
      preconditionFailure("No external jobs")
    }
  }

  @MainActor static func run(in directory: URL) async throws {
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "notices.store"))
    let context = store.container.mainContext
    let draft = ContentDraft(title: "Launch", originalText: "Start")
    context.insert(draft)
    let source = WorkflowStepDefinition(kind: .originalText)
    let music = WorkflowStepDefinition(kind: .generateMusic, title: "Score", orderIndex: 1)
    let rewrite = WorkflowStepDefinition(kind: .rewrite, orderIndex: 2)
    let executor = Executor()
    let engine = WorkflowExecutionEngine(context: context, executor: executor)
    var notices: [GenerationNotice] = []
    engine.onStepFinished = { step, run in
      if let notice = GenerationNotice(step: step, in: run) { notices.append(notice) }
    }
    func execute(_ steps: [WorkflowStepDefinition]) async throws -> WorkflowRun {
      notices = []
      let run = try engine.createRun(for: draft, workflow: nil, baseSteps: steps)
      try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
      return run
    }

    // Music reports while the flow keeps going. The flow's own notice then replaces it.
    let finished = try await execute([source, music, rewrite])
    precondition(notices.map(\.title) == ["Music ready"] && notices[0].body.hasSuffix("Score"))
    let end = GenerationNotice(flow: finished)!
    precondition(end.title == "Flow complete" && end.body.contains("3 of 3") && end.draftID == draft.id)
    precondition(end.id == notices[0].id)

    // The end of the flow covers its last step, so there is only one notice.
    _ = try await execute([source, rewrite, WorkflowStepDefinition(kind: .generateMusic, orderIndex: 3)])
    precondition(notices.isEmpty)

    // Rerunning a finished flow skips the music, and says nothing about it.
    try await engine.execute(run: finished, originalText: draft.originalText, storageHealth: .persistent)
    precondition(notices.isEmpty)

    executor.failing = music.id
    let failed = try await execute([source, music, rewrite])
    precondition(notices.map(\.title) == ["Music failed"])
    let failure = GenerationNotice(flow: failed)!
    precondition(failure.title == "Flow failed" && failure.body.contains(failed.result(for: music.id)!.errorMessage!))
    executor.failing = nil

    // Stop is the user's own action.
    notices = []
    executor.holds = true
    let stopped = try engine.createRun(for: draft, workflow: nil, baseSteps: [source, music, rewrite])
    let task = Task { @MainActor in
      _ = try await engine.execute(run: stopped, originalText: draft.originalText, storageHealth: .persistent)
    }
    while executor.hold == nil { await Task.yield() }
    task.cancel()
    executor.hold?.resume()
    try await task.value
    precondition(stopped.status == .stopped && notices.isEmpty && GenerationNotice(flow: stopped) == nil)

    let video = GenerationNotice(.video, id: UUID(), draftID: draft.id, name: "A sunrise", error: CocoaError(.fileNoSuchFile))
    precondition(video.title == "Video failed" && video.body.hasPrefix("A sunrise\n"))
    print("PASS: Video, music and flow notifications")
  }
}
