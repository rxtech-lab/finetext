import AppKit
import AVFoundation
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
      if prompt.contains("before any picture is made") { return (#"{"durationSeconds":20}"#, "director", nil) }
      return (try await generator(prompt), "director", nil)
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
        precondition(turn.prompt.contains("Magic Move") && turn.prompt.contains("shared objects and their motion in MyComposition"))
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
        precondition(turn.prompt.contains("never jumps, disappears or appears twice"))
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
    try await verifyRenderTurn()
    try await verifySections(text)
    if let path = ProcessInfo.processInfo.environment["FINETEXT_RENDER_CLI"] {
      try await verifyLocalRender(bundle: URL(fileURLWithPath: path), directory: tempDir)
    }
    print("PASS: stepwise animation, rollback, placeholders, frame review, export fixes, retry and complete-file fallback")
  }

  /// Optional offline integration check with a signed CLI and a disposable project.
  @MainActor private static func verifyLocalRender(bundle: URL, directory: URL) async throws {
    let transport = LiveFilmStudioTransport(cli: FilmStudioCLI(bundle: bundle), directory: directory)
    let client = FilmStudioClient(transport: transport)
    var step = WorkflowStepDefinition(kind: .generateVideo, durationSeconds: 420, aspectRatio: "16:9")
    step.agentMotion = true
    step.renderSettings = FilmRenderSettings(shortEdge: 720, fps: 24)
    var film = try FilmStudioComposition(step: step, text: "Seven minute export")
    var design = MotionSections(film: film, visuals: [], audio: [], concept: nil)
    for number in 1...film.sectionCount {
      let color = String(format: "#%02x3456", 20 * number)
      try design.append(clipBody(number).replacingOccurrences(of: "#123456", with: color))
    }
    try film.applyDraft(design.source, cuts: [], visuals: [])
    let clip = try await client.stage(film, filmID: nil)
    try await client.checkComposition(clip, frames: 9072..<10080)
    let turn = VideoRenderTurn()
    try turn.submit {
      let output = try await client.renderSequence(video: clip, audio: [], title: "Long export test")
      let asset = AVURLAsset(url: output.localFileURL!)
      let duration = try await asset.load(.duration).seconds
      precondition(abs(duration - 420) < 0.05)
      let generator = AVAssetImageGenerator(asset: asset)
      var reds = [Int]()
      for index in 0..<10 {
        let frame = try await generator.image(at: CMTime(seconds: Double(index * 42 + 10), preferredTimescale: 24)).image
        let image = NSBitmapImageRep(cgImage: frame)
        let pixel = image.colorAt(x: 40, y: 40)!.usingColorSpace(.sRGB)!
        reds.append(Int(pixel.redComponent * 255))
      }
      precondition(zip(reds, reds.dropFirst()).allSatisfy { $0 < $1 }, "Missing clip in export: \(reds)")
      return "PASS: Film Studio exported 420 seconds with ten distinct sections \(reds)"
    }
    let result = try await turn.finish()
    print(result!)
  }

  static func clipBody(_ number: Int) -> String {
    """
    // Chapter \(number)
    const frame = useCurrentFrame();
    return <AbsoluteFill style={{backgroundColor:'#123456'}}><div style={{left:frame}}>Chapter \(number)</div></AbsoluteFill>;
    """
  }

  @MainActor private static func verifySections(_ model: ModelRef) async throws {
    var step = WorkflowStepDefinition(kind: .generateVideo, modelRef: model, durationSeconds: 420, aspectRatio: "16:9")
    step.agentMotion = true
    step.videoLength = .custom
    let script = (1...10).map { "Topic \(String(format: "%02d", $0))." }.joined(separator: " ")
    let film = try FilmStudioComposition(step: step, text: script)
    precondition(film.sectionCount == 10)
    let visuals = ["a", "b", "a"].map { FilmStudioClip(kind: .video, filmID: "film", sourceID: "video:" + $0, duration: 4) }
    var design = MotionSections(film: film, visuals: visuals, audio: [], concept: "Paper city")
    for i in 0..<10 {
      let cut = i == 0 || i == 5 ? "\n```json\n{\"cuts\":[{\"index\":\(i / 5),\"start\":1,\"end\":3}]}\n```" : ""
      precondition(design.frames == (i * 1260)..<((i + 1) * 1260))
      precondition(design.prompt.contains("Paper city") && design.prompt.contains("Topic \(String(format: "%02d", i + 1))"))
      if i == 0 { precondition(!design.prompt.contains("Topic 10")) }
      if i == 1 {
        do {
          try design.append(clipBody(0).replacingOccurrences(of: "// Chapter 0", with: "// New heading"))
          preconditionFailure("A new comment does not make a new clip")
        } catch FilmStudioError.invalidComposition {}
      }
      try design.append("```tsx\n\(clipBody(i))\n```" + cut)
    }
    precondition(design.cuts.map(\.index) == [0, 1] && design.cuts.map(\.start) == [1, 211])
    var combined = film
    try combined.applyDraft(design.source, cuts: design.cuts, visuals: visuals)
    let saved = try combined.source()
    precondition(saved.contains("COMPOSITION_DURATION_IN_FRAMES = 12600;"))
    let cuts = try MotionCut.read(source: saved, visuals: visuals, seconds: 420)
    precondition(cuts.map(\.source) == ["video:a", "video:b"])

    // Both the tool-based reviewer and a text-only model get the same assembled file.
    for withReview in [false, true] {
      let transport = AgentFilmTransport(film: FilmFixture.film)
      await transport.setRejectFrame(false)
      let calls = Mutex<[Int]>([])
      let reviews = Mutex(0)
      let plans = Mutex(0)
      let review: MotionDesigner = { session, turn, _ in
        precondition(turn.frames != nil && turn.prompt.contains("<Clip10 />"))
        reviews.withLock { $0 += 1 }
        return .init(text: "Done")
      }
      let executor = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport), textGenerator: { prompt, _ in
        if prompt.contains("before any picture is made") {
          precondition(prompt.contains("Aim for about 420 seconds") && prompt.contains("flexible target"))
          plans.withLock { $0 += 1 }
          return (#"{"concept":"Paper city","durationSeconds":412}"#, "director", nil)
        }
        guard let match = prompt.firstMatch(of: /Design clip (\d+) of 10/), let number = Int(match.1) else {
          preconditionFailure("Never request a second full-length design")
        }
        let count = calls.withLock { $0.append(number); return $0.count }
        if count == 3 { throw APIError.http(0, "Disconnected") }
        if count == 2 { return (clipBody(1), "director", nil) }
        return (clipBody(number), "director", 0.01)
      }, motionDesigner: withReview ? review : nil, imageGenerator: { _, _, _ in nil })
      let input = StepExecutionInput(runID: UUID(), draftID: UUID(), originalText: script, upstreamText: script,
        step: step, upstreamReferences: [], upstreamMediaIDs: [], existingFilmID: nil, existingItemID: nil, existingJobID: nil)
      do {
        _ = try await executor.execute(input)
        preconditionFailure("The interrupted clip should be resumable")
      } catch APIError.http {}
      let output = try await executor.execute(input)
      precondition(output.mediaAssets.last?.filmStudioAssetID == "remotion:item")
      precondition(calls.withLock { $0 } == [1, 2, 2] + Array(2...10))
      precondition(plans.withLock { $0 } == 1 && step.videoSeconds == 420)
      precondition(reviews.withLock { $0 } == (withReview ? 1 : 0))
      let boundaries = (0...10).map { ($0 * 412 / 10) * 30 }
      let expected = (0..<10).map { boundaries[$0]...(boundaries[$0 + 1] - 1) }
      check(await transport.checkedFrames == expected)
      check(await transport.clips == ["remotion:item 0-412"])
      check(await transport.generated.isEmpty, "Extra design calls must not submit paid media jobs")
    }
    print("PASS: seven-minute design in ten timed clips, independent generation, retry, frame checks, cutaways and one export")
  }

  @MainActor private static func verifyRenderTurn() async throws {
    let turn = VideoRenderTurn()
    let (gate, release) = AsyncStream<Void>.makeStream()
    var exports = 0
    precondition(turn.beginTool() && !turn.beginTool())
    try turn.submit {
      exports += 1
      for await _ in gate { break }
      return "Rendered"
    }
    turn.endTool()
    // No need to wait out an MCP timeout. Submission returns while the export is blocked.
    precondition(turn.submitted && !turn.beginTool())
    try turn.submit { preconditionFailure("Duplicate export") }
    release.finish()
    check(try await turn.finish() == "Rendered" && exports == 1)
    precondition(!turn.beginTool())

    let failed = VideoRenderTurn()
    try failed.submit { throw FilmStudioError.toolError("Disk full") }
    do {
      _ = try await failed.finish()
      preconditionFailure("An export failure must reach the chat")
    } catch FilmStudioError.toolError("Disk full") {}

    let stopped = VideoRenderTurn()
    try stopped.submit {
      try await Task.sleep(for: .seconds(600))
      return "Unexpected completion"
    }
    stopped.cancel()
    do {
      _ = try await stopped.finish()
      preconditionFailure("Stop must cancel the export")
    } catch is CancellationError {}
    precondition(!stopped.beginTool())

    // Stop a queued render without waiting for an unrelated export to finish.
    let queue = LocalVideoRenderQueue()
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (first, unblock) = AsyncStream<Void>.makeStream()
    let active = Task {
      try await queue.enqueue(label: "active") {
        signal.finish()
        for await _ in first { break }
      }
    }
    for await _ in started { break }
    let queued = VideoRenderTurn()
    try queued.submit {
      try await queue.enqueue(label: "queued") { "Unexpected export" }
    }
    await Task.yield()
    queued.cancel()
    do {
      _ = try await queued.finish()
      preconditionFailure("Stop must remove the waiting render")
    } catch is CancellationError {}
    unblock.finish()
    try await active.value
    check(await queue.completedOrder == ["active"])
    print("PASS: nonblocking render submission, single export, project access guard, failure and Stop")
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
        precondition(prompt.contains("Magic Move") && prompt.contains("Draw each shared object once"))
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
