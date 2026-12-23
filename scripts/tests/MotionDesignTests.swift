import AppKit
import Foundation
import SwiftData
import Synchronization

/// The agent builds an animation in steps: a skeleton, one scene per edit, a look at the frames, then the render.
enum MotionDesignTests {
  /// Runs become unusable when their container is released.
  @MainActor private static var containers: [ModelContainer] = []
  static let todo = MotionDesignSession.placeholder
  static let skeleton = """
  import React from 'react';
  import {AbsoluteFill} from 'remotion';
  const One = () => <AbsoluteFill>{/* \(todo): paper city */}</AbsoluteFill>;
  const Two = () => <AbsoluteFill>{/* \(todo): sunrise */}</AbsoluteFill>;
  export const MyComposition = () => <AbsoluteFill><One /><Two /></AbsoluteFill>;
  """
  static let first = "{/* \(todo): paper city */}", second = "{/* \(todo): sunrise */}"

  static func writeFrames(_ count: Int, to folder: String) throws {
    let folder = URL(filePath: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let context = CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    for index in 0..<count { try png.write(to: folder.appending(path: "frame-\(index * 100)-\(UUID()).png")) }
  }

  /// `precondition` can't evaluate async values itself.
  private static func check(_ value: Bool, _ message: String = "", line: UInt = #line) {
    precondition(value, message, line: line)
  }

  private static func isRejected(_ action: @Sendable () async throws -> String) async -> String? {
    do { _ = try await action(); return nil } catch let error as MotionDesignSession.StepError { return error.localizedDescription } catch {
      preconditionFailure("Unexpected \(error)")
    }
  }

  @MainActor private static func run(_ tempDir: URL, _ transport: AgentFilmTransport, text: ModelRef,
                                     generator: @escaping @Sendable (String) async throws -> String = { _ in preconditionFailure("No complete file is needed") },
                                     designer: @escaping MotionDesigner) throws -> (WorkflowExecutionEngine, WorkflowRun, WorkflowStepDefinition) {
    let executor = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport), textGenerator: { prompt, _ in
      (try await generator(prompt), "director", nil)
    }, motionDesigner: designer, imageGenerator: { _, _, _ in nil })
    let store = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    containers.append(store.container)
    let engine = WorkflowExecutionEngine(context: store.container.mainContext, executor: executor, mediaDirectory: tempDir)
    let draft = ContentDraft(title: "Film", originalText: "Draft", enabledPlatforms: [.youtube])
    store.container.mainContext.insert(draft)
    var motion = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, modelRef: text, durationSeconds: 20, aspectRatio: "16:9")
    motion.agentMotion = true
    return (engine, try engine.createRun(for: draft, workflow: nil, baseSteps: [motion]), motion)
  }

  @MainActor static func verify(tempDir: URL, text: ModelRef) async throws {
    // The default transport rejects one frame of the first full export.
    let transport = AgentFilmTransport(film: FilmFixture.film)
    let turns = Mutex<[MotionDesignSession.Turn]>([])
    let (engine, run, motion) = try run(tempDir, transport, text: text) { session, turn, _ in
      let number = turns.withLock { $0.append(turn); return $0.count }
      func source() async -> String? { await transport.compositions["item"]?["compositionSource"].map(MotionSource.body) }
      switch number {
      case 1:
        precondition(turn.prompt.contains("write_video") && turn.prompt.contains(todo) && !turn.prompt.contains("Reply with one ```tsx"))
        check(await isRejected { try await session.edit("a", with: "b") } != nil, "There is no file to edit yet")
        let saved = try await session.write(skeleton, summary: "Skeleton")
        precondition(saved.contains("2 still to draw"))
        check(await isRejected { try await session.edit("AbsoluteFill", with: "div") }?.contains("exactly one place") == true)
        // An edit that doesn't compile leaves the working file in the session and in Film Studio.
        await transport.setRejectSource(true)
        let broken = await isRejected { try await session.edit(first, with: "<div>") }
        await transport.setRejectSource(false)
        precondition(broken?.contains("unexpected token") == true)
        check(await source() == skeleton)
        check(try await session.read() == skeleton)
        check(await isRejected { try await session.edit(first, with: "{fetch('/')}") } != nil)
        // Parallel calls are applied one after the other, so neither edit is lost.
        async let one = session.edit(first, with: "<div>City</div>", summary: "Scene 1")
        async let two = session.edit("<One /><Two />", with: "<One />\n<Two />")
        _ = try await (one, two)
        // The agent stops too early.
        return .init(text: "Done", modelID: "director", costUSD: 0.01)
      case 2:
        precondition(turn.frames == nil && turn.prompt.contains("still placeholders") && turn.prompt.contains("City") && turn.prompt.contains("sunrise"))
        _ = try await session.edit(second, with: "<div>Sun</div>")
      case 3:
        precondition(turn.frames.flatMap(NSImage.init(data:)) != nil, "The review shows rendered frames")
        _ = try await session.edit("Sun<", with: "Sunrise<")
      case 4:
        precondition(turn.prompt.contains("completely off the canvas in some frames"), "An export error goes back to the agent")
        _ = try await session.edit("Sunrise<", with: "Morning<")
      default: preconditionFailure("Too many turns")
      }
      return .init(text: "Done", modelID: "director", costUSD: 0.01)
    }
    _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent)
    let result = run.result(for: motion.id)
    precondition(run.status == .completed && turns.withLock { $0.count } == 4, result?.errorMessage ?? "")
    let final = await transport.compositions["item"]?["compositionSource"].map(MotionSource.body)
    precondition(final?.contains("City") == true && final?.contains("Morning") == true && final?.contains(todo) == false)
    let key = AgentActivity.Key(runID: run.id, stepID: motion.id)
    let entries = AgentActivity.shared.entries(for: key)
    precondition(entries.contains { $0.kind == .tool(.motionDesign, attempt: 1, state: .completed) && $0.summary == "Skeleton" })
    precondition(entries.filter { $0.kind == .tool(.motionEdit, attempt: 1, state: .completed) }.count == 5)
    precondition(entries.contains { $0.kind == .tool(.motionEdit, attempt: 1, state: .completed) && $0.text.contains("+ <div>City</div>") })
    precondition(AgentActivity.shared.previews[key]?.animation?.contains("Morning") == true)

    try await verifyRetry(tempDir: tempDir, text: text)
    try await verifyFallback(tempDir: tempDir, text: text)
    try await verifyCutaways()
    print("PASS: stepwise animation, rollback, placeholders, frame review, export fixes, retry and complete-file fallback")
  }

  /// A finished design is kept when the render fails, and an unfinished one continues where it stopped.
  @MainActor private static func verifyRetry(tempDir: URL, text: ModelRef) async throws {
    let transport = AgentFilmTransport(film: FilmFixture.film)
    await transport.setRejectFrame(false)
    let count = Mutex(0)
    let (engine, run, motion) = try run(tempDir, transport, text: text) { session, turn, _ in
      switch count.withLock({ $0 += 1; return $0 }) {
      case 1:
        _ = try await session.write(skeleton)
        _ = try await session.edit(first, with: "<div>City</div>")
        throw APIError.http(0, "Connection lost")
      case 2:
        precondition(turn.prompt.contains("City") && turn.prompt.contains("already started"), "Continue from the unfinished file")
        _ = try await session.edit(second, with: "<div>Sun</div>")
      case 3: throw APIError.http(400, "This model does not accept images")
      default: preconditionFailure("A finished file needs no more turns")
      }
      return .init(text: "Done")
    }
    _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent)
    precondition(run.result(for: motion.id)?.state == .failed && count.withLock { $0 } == 1)
    await transport.setFailRender(true)
    _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent, scope: .failedOnly)
    precondition(run.result(for: motion.id)?.state == .failed && count.withLock { $0 } == 3)
    await transport.setFailRender(false)
    _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent, scope: .failedOnly)
    precondition(run.status == .completed && count.withLock { $0 } == 3)
  }

  @MainActor private static func verifyFallback(tempDir: URL, text: ModelRef) async throws {
    let sample = StudioWorkflowTests.motionSample
    let designers: [(asks: Int, MotionDesigner)] = [
      (1, { _, _, _ in nil }),
      (1, { _, _, _ in throw APIError.http(400, "Tools are not supported") }),
      (0, { _, _, _ in .init(text: "```tsx\n\(sample)\n```") }),
    ]
    for (asks, designer) in designers {
      let transport = AgentFilmTransport(film: FilmFixture.film)
      await transport.setRejectFrame(false)
      let requests = Mutex(0)
      let (engine, run, motion) = try run(tempDir, transport, text: text, generator: { prompt in
        precondition(prompt.contains("Reply with one ```tsx") && !prompt.contains("write_video"))
        requests.withLock { $0 += 1 }
        return "```tsx\n\(sample)\n```"
      }, designer: designer)
      _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent)
      precondition(run.status == .completed && requests.withLock { $0 } == asks, run.result(for: motion.id)?.errorMessage ?? "")
    }
  }

  @MainActor private static func verifyCutaways() async throws {
    let transport = AgentFilmTransport(film: FilmFixture.film)
    var step = WorkflowStepDefinition(kind: .generateVideo, durationSeconds: 20, aspectRatio: "16:9")
    step.agentMotion = true
    let visual = FilmStudioClip(kind: .video, filmID: "film", sourceID: "video:take", duration: 5)
    func session() throws -> MotionDesignSession {
      MotionDesignSession(try FilmStudioComposition(step: step, text: "Draft"), filmStudio: FilmStudioClient(transport: transport),
                          filmID: "film", audio: [], visuals: [visual], concept: nil, model: "director")
    }
    let design = try session()
    check(await design.turn().prompt.contains("place_cutaways"))
    await design.begin()
    _ = try await design.write(StudioWorkflowTests.motionSample)
    check(await design.unfinished?.contains("place_cutaways") == true)
    check(await isRejected { try await design.placeCutaways([.init(index: 3, start: 0, end: 1)]) } != nil)
    _ = try await design.placeCutaways([.init(index: 0, start: 2, end: 4)])
    check(await design.unfinished == nil)
    await design.end()
    check(await isRejected { try await design.write(skeleton) } != nil, "Late calls are refused")
    let copy = try session()
    try await copy.restore(await design.savedReply!)
    check(await copy.unfinished == nil)
    let cuts = await copy.composition.cuts
    precondition(cuts.count == 1 && cuts[0].source == "video:take" && cuts[0].end == 4)
  }
}
