import AppKit
import AVFoundation
import Foundation
import MotionPortable
import SwiftData
import Synchronization

extension MotionDesignSession {
  /// A film in one file.
  func write(_ source: String, summary: String = "") async throws -> String {
    try await write([MotionFile(path: MotionFiles.entry, source: source)], summary: summary)
  }
}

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

  static func writeFrames(_ numbers: [Int], to folder: String) throws {
    let folder = URL(filePath: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let context = CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    for index in numbers { try png.write(to: folder.appending(path: "frame-\(index)-\(UUID()).png")) }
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
        // A scene that doesn't render stays in the agent's file, while Film Studio keeps the working one.
        let broken = await isRejected { try await session.edit(first, with: "<path pathLength={1} /><path pathLength={1} />") }
        precondition(broken?.contains("unsupported-svg-attribute") == true && broken?.contains("do not send it again") == true)
        check(await source() == skeleton)
        check(try await session.read().contains("pathLength"))
        check(await session.unfinished?.contains("pathLength") == true)
        // If one edit doesn't match, none are applied.
        check(await isRejected { try await session.edit([.init(old: "<path pathLength={1} /><path", new: "<path"), .init(old: "missing", new: "")]) }?
          .contains("Edit 2 of 2") == true)
        check(await isRejected { try await session.edit([]) } != nil)
        // Several small edits repair it in one step.
        _ = try await session.edit([.init(old: "<path pathLength={1} /><path", new: "<path /><path"), .init(old: " pathLength={1}", new: "")])
        check(await source()?.contains("<path /><path />") == true)
        check(await isRejected { try await session.edit("<path /><path />", with: "{fetch('/')}") } != nil)
        check(await source()?.contains("<path /><path />") == true)
        // Parallel calls are applied one after the other, so neither edit is lost.
        async let one = session.edit("{fetch('/')}", with: "<div>City</div>", summary: "Scene 1")
        async let two = session.edit("<One /><Two />", with: "<One />\n<Two />")
        _ = try await (one, two)
        // The agent stops too early.
        return .init(text: "Done", modelID: "director", costUSD: 0.01)
      case 2:
        precondition(turn.sheets.isEmpty && turn.prompt.contains("still placeholders") && turn.prompt.contains("City") && turn.prompt.contains("sunrise"))
        _ = try await session.edit(second, with: "<div>Sun</div>")
      case 3:
        precondition(turn.sheets.count == 2 && turn.sheets.allSatisfy { NSImage(data: $0) != nil }, "The review shows rendered frames")
        precondition(turn.prompt.contains("Check occlusion") && turn.prompt.contains("props hiding faces"))
        precondition(turn.prompt.contains("never jumps, disappears or appears twice"))
        _ = try await session.edit("Sun<", with: "Sunrise<")
        // The film is finished, so an edit left broken is dropped at the end of the turn.
        check(await isRejected { try await session.edit("Sunrise<", with: "<path pathLength={1} /><") } != nil)
      case 4:
        precondition(!turn.sheets.isEmpty && turn.prompt.contains("Sunrise<") && !turn.prompt.contains("<path pathLength="))
        check(await transport.reviewSamples.count == 2, "Review the repaired frames before export")
      case 5:
        precondition(turn.prompt.contains("completely off the canvas in some frames"), "An export error goes back to the agent")
        _ = try await session.edit("Sunrise<", with: "Morning<")
      default: preconditionFailure("Too many turns")
      }
      return .init(text: "Done", modelID: "director", costUSD: 0.01)
    }
    _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent)
    let result = run.result(for: motion.id)
    precondition(run.status == .completed && turns.withLock { $0.count } == 5, result?.errorMessage ?? "")
    let final = await transport.compositions["item"]?["compositionSource"].map(MotionSource.body)
    precondition(final?.contains("City") == true && final?.contains("Morning") == true && final?.contains(todo) == false)
    let key = AgentActivity.Key(runID: run.id, stepID: motion.id)
    let entries = AgentActivity.shared.entries(for: key)
    precondition(entries.contains { $0.kind == .tool(.motionDesign, attempt: 1, state: .completed) && $0.summary == "Skeleton" })
    precondition(entries.filter { $0.kind == .tool(.motionEdit, attempt: 1, state: .completed) }.count == 6)
    precondition(entries.contains { $0.kind == .tool(.motionEdit, attempt: 1, state: .completed) && $0.text.contains("+ <div>City</div>") })
    precondition(AgentActivity.shared.previews[key]?.animation?.contains("Morning") == true)

    try verifyLayerReview()
    try verifyFileText()
    try await verifyFiles()
    try await verifyRetry(tempDir: tempDir, text: text)
    try await verifyFallback(tempDir: tempDir, text: text)
    try await verifyCutaways()
    try await verifyRenderTurn()
    try await verifySections(text)
    if let path = ProcessInfo.processInfo.environment["FINETEXT_RENDER_CLI"] {
      try await verifyLocalFiles(bundle: URL(fileURLWithPath: path), directory: tempDir)
      try await verifyLocalRender(bundle: URL(fileURLWithPath: path), directory: tempDir)
    }
    print("PASS: stepwise animation, rollback, placeholders, frame review, export fixes, retry and complete-file fallback")
  }

  private static func verifyLayerReview() throws {
    var step = WorkflowStepDefinition(kind: .generateVideo, durationSeconds: 420, aspectRatio: "16:9")
    step.agentMotion = true
    let film = try FilmStudioComposition(step: step, text: "Two people and a laptop")
    let section = MotionSections(film: film, visuals: [], audio: [], concept: nil)
    for prompt in [section.prompt, film.motionPrompt(visuals: []), film.motionPrompt(visuals: [], inSteps: true)] {
      precondition(prompt.contains("later siblings paint over earlier ones") && prompt.contains("below the chin"))
      precondition(prompt.contains("behind subjects") && !prompt.contains("above both scene Sequences"))
    }
    let files = MotionFiles(project: [.init(path: MotionFiles.entry, source: skeleton),
                                      .init(path: "src/clips/Clip4.tsx", source: "// Review frames: 1230, 1230, 99999\nreturn null")])
    let frames = film.reviewFrames(in: files)
    precondition(frames.contains(3 * 1260 + 1230) && frames == Set(frames).sorted() && frames.count == 60)
    precondition(frames.allSatisfy { (0..<12600).contains($0) })
    // Every join is reviewed from both sides, also in the longest films with the fewest samples per clip.
    step.durationSeconds = 1800
    let long = try FilmStudioComposition(step: step, text: "Two people and a laptop")
    precondition(long.sectionCount == 24)
    for film in [film, long] {
      let frames = film.reviewFrames(in: files)
      precondition(frames == Set(frames).sorted() && frames.count <= 72)
      for index in 1..<film.sectionCount {
        let join = film.sectionSeconds(index).lowerBound * film.fps
        precondition(frames.contains(join - 1) && frames.contains(join))
      }
    }
    precondition(film.joinChecks.contains("They join at 42s, 84s,"))
    print("PASS: SVG depth guidance and bounded local-to-global frame sampling")
  }

  // MARK: - Several files

  static let project = [
    MotionFile(path: "src/theme.ts", source: "export const accent = '#65e5c2';"),
    MotionFile(path: "scenes/City.tsx", source: scene("City", "../theme")),
    MotionFile(path: "./src/scenes/Sun.tsx", source: scene("Sun", "../theme")),
    MotionFile(path: MotionFiles.entry, source: """
      import React from 'react';
      import {AbsoluteFill} from 'remotion';
      import {City} from './scenes/City';
      import {Sun} from './scenes/Sun';
      export const MyComposition = () => <AbsoluteFill><City /><Sun /></AbsoluteFill>;
      """),
  ]

  private static func scene(_ name: String, _ theme: String) -> String {
    """
    import React from 'react';
    import {AbsoluteFill} from 'remotion';
    import {accent} from '\(theme)';
    export const \(name) = () => <AbsoluteFill style={{backgroundColor: accent}}>{/* \(todo): \(name) */}</AbsoluteFill>;
    """
  }

  private static func rejects(_ action: () throws -> MotionFiles) -> String {
    do { _ = try action(); preconditionFailure("Expected an error") } catch { return error.localizedDescription }
  }

  private static func verifyFileText() throws {
    // A film in one file is just its source, as in earlier versions.
    precondition(MotionFiles(skeleton).text == skeleton && MotionFiles(skeleton).listing == skeleton && MotionFiles(skeleton).isSingle)
    let files = try MotionFiles("").writing(project)
    let city = "src/scenes/City.tsx"
    precondition(files.paths == [MotionFiles.entry, city, "src/scenes/Sun.tsx", "src/theme.ts"])
    precondition(files.text.hasPrefix("import React") && MotionFiles(files.text) == files && MotionFiles(files.listing) == files)
    try MotionSource.check(files.text, allows3D: false)

    // The size, cut list and saved replies go through the same text.
    let cut = MotionCut(source: "video:take", start: 1, end: 2)
    let saved = try MotionSource.assemble(files.text, width: 640, height: 360, fps: 30, seconds: 4, cuts: [cut])
    let entry = MotionFiles(saved).sources[MotionFiles.entry]!
    precondition(entry.contains(MotionCut.marker) && entry.contains("COMPOSITION_WIDTH = 640") && MotionFiles(saved).paths == files.paths)
    precondition(MotionSource.body(saved) == files.text)
    precondition(try! MotionSource.extract(MotionDesignSession.reply(code: files.text, cuts: [])) == files.text)

    // Translation covers every file and leaves the paths alone.
    let words = try files.editing([.init(path: city, old: "{/* \(todo): City */}", new: "<div>Paper city</div>"),
                                   .init(path: "scenes/Sun.tsx", old: "{/* \(todo): Sun */}", new: "<div>Sunrise</div>")])
    let motion = MotionText(words.text)
    precondition(motion.entries.map(\.text) == ["Paper city", "Sunrise"])
    let translated = MotionFiles(motion.replacing(["Paper city": "Ciudad", "Sunrise": "Amanecer"]))
    precondition(translated.paths == files.paths && translated.sources["src/scenes/Sun.tsx"]!.contains("Amanecer"))

    // The live preview compiles the same files.
    let film = FilmPreview(width: 640, height: 360, fps: 30, seconds: 4, animation: saved, cuts: [], audio: [], visuals: [])
    let graph = try PortableCompiler().compile(files: film.project!, entry: "src/index.tsx")
    precondition(files.paths.allSatisfy { graph.modules[$0] != nil })
    precondition(try! JSONDecoder().decode(FilmPreview.self, from: JSONEncoder().encode(film)) == film)

    // An edit finds its file by path, or by text that is in only one place.
    precondition(try! files.editing([.init(old: "#65e5c2", new: "#ffffff")]).sources["src/theme.ts"]!.contains("#ffffff"))
    precondition(rejects { try files.editing([.init(old: "backgroundColor", new: "color")]) }.contains("src/scenes/City.tsx, src/scenes/Sun.tsx"))
    precondition(rejects { try files.editing([.init(path: "src/None.tsx", old: "a", new: "b")]) }.contains("src/theme.ts"))
    precondition(try! files.editing([.init(path: city, old: "backgroundColor", new: "color")]).sources["src/scenes/Sun.tsx"]!.contains("backgroundColor"))

    // Path lines copied from a listing never split a file.
    let copied = try files.writing([.init(path: city, source: "// @file \(city)\n" + scene("City", "../theme"))])
    precondition(copied == files)
    for path in ["src/../a.ts", "../a.ts", "src/a.css", "src/.a.ts", "src/a b.ts", "src/index.ts", "Root.tsx", "src/scenes/city.tsx", ""] {
      precondition(rejects { try files.writing([.init(path: path, source: "export {}")]) }.contains("No files were changed"), path)
    }
    precondition(rejects { try files.writing([], deleting: [MotionFiles.entry]) }.contains("can’t be deleted"))
    precondition(rejects { try files.writing([]) }.contains("Pass files"))

    func problem(_ files: MotionFiles) -> String {
      do { try MotionSource.check(files.text, allows3D: false); return "" } catch { return error.localizedDescription }
    }
    precondition(problem(try! files.writing([], deleting: ["src/theme.ts"])).contains("src/scenes/City.tsx: There is no file for the import ../theme"))
    precondition(problem(try! files.writing([.init(path: city, source: "fetch('/')")])).contains("src/scenes/City.tsx: Remove"))
    precondition(problem(try! MotionFiles("").writing([project[0]])).contains("Export MyComposition from src/Composition.tsx"))

    let trace = MotionSource.problem("""
      tsgo: ../../../Users/me/Movies/FineText 1A2B.rxfilmstudio/Renders/.export-1/inputs/src/scenes/City.tsx(3,28): error TS17008: No closing tag.
      /private/var/folders/x/motionswift-compiler-1/typescript/lib/lib.es5.d.ts
      ../../../Users/me/Movies/FineText 1A2B.rxfilmstudio/Renders/.export-1/inputs/src/scenes/City.tsx
      """)
    precondition(trace == "tsgo: src/scenes/City.tsx(3,28): error TS17008: No closing tag.", trace ?? "")
  }

  @MainActor private static func verifyFiles() async throws {
    let transport = AgentFilmTransport(film: FilmFixture.film)
    var step = WorkflowStepDefinition(kind: .generateVideo, durationSeconds: 20, aspectRatio: "16:9")
    step.agentMotion = true
    func session() throws -> MotionDesignSession {
      MotionDesignSession(try FilmStudioComposition(step: step, text: "Draft"), filmStudio: FilmStudioClient(transport: transport),
                          filmID: "film", audio: [], visuals: [], concept: nil, model: "director")
    }
    func film() async -> MotionFiles { MotionFiles(MotionSource.body(await transport.compositions["item"]!["compositionSource"]!)) }
    let design = try session()
    await design.begin()
    check(try await design.write(project).contains("2 still to draw:\nsrc/scenes/City.tsx: "))
    check(await film() == (try MotionFiles("").writing(project)))

    // One call replaces a scene and adds a helper. The error stays in the agent's files only.
    let broken = [MotionFile(path: "src/scenes/City.tsx", source: scene("City", "../theme").replacingOccurrences(of: "{/* \(todo): City */}", with: "<path pathLength={1} />")),
                  MotionFile(path: "src/shapes.ts", source: "export const roof = 'M0 0L10 10';")]
    check(await isRejected { try await design.write(broken) }?.contains("unsupported-svg-attribute") == true)
    check(await film().sources["src/shapes.ts"] == nil)
    check(try await design.read("src/scenes/City.tsx").contains("pathLength"))
    check(try await design.read().contains("// @file src/shapes.ts"))
    check(await isRejected { try await design.read("src/None.tsx") }?.contains("src/theme.ts") == true)
    let turn = await design.turn(fixing: await design.unfinished)
    precondition(turn.prompt.contains("// @file src/Composition.tsx") && turn.prompt.contains("src/theme.ts for the palette"))

    // Edits in several files are one step.
    _ = try await design.edit([.init(path: "src/scenes/City.tsx", old: "<path pathLength={1} />", new: "<div>City</div>"),
                               .init(path: "src/scenes/Sun.tsx", old: "{/* \(todo): Sun */}", new: "<div>Sun</div>"),
                               .init(path: "src/theme.ts", old: "#65e5c2", new: "#ffcc00")])
    check(await design.unfinished == nil)
    _ = try await design.write([], deleting: ["src/shapes.ts"])
    await design.end()
    let final = await film()
    precondition(final.paths.count == 4 && final.sources["src/theme.ts"]!.contains("#ffcc00") && final.sources["src/scenes/City.tsx"]!.contains("City</div>"))

    // A retry continues with the same files.
    let copy = try session()
    try await copy.restore(await design.savedReply!)
    check(await copy.code == final.text)
    check(await copy.unfinished == nil)

    // A one-shot refinement can edit any file, or send only the files it changes.
    let source = await transport.compositions["item"]!["compositionSource"]!
    let video = FilmStudioClip(kind: .video, filmID: "film", sourceID: "remotion:item", duration: 20)
    let original = FilmStudioClient.EditableComposition(video: video, source: source, width: 1920, height: 1080, fps: 30, seconds: 20)
    precondition(original.editPrompt("Red").contains("// @file src/theme.ts"))
    for reply in ["<<<<<<< SEARCH\nexport const accent = '#ffcc00';\n=======\nexport const accent = '#ff0000';\n>>>>>>> REPLACE",
                  "```tsx\n// @file src/theme.ts\nexport const accent = '#ff0000';\n```"] {
      let refined = MotionFiles(try original.refined(with: reply, instructions: "Red", visuals: []).source())
      precondition(refined.paths == final.paths && refined.sources["src/theme.ts"]!.contains("#ff0000"))
    }
    print("PASS: several animation files, kept errors, edits across files, path rules, translation, preview and retry")
  }

  /// The same with a signed CLI: what the renderer reports, and what it saves.
  @MainActor private static func verifyLocalFiles(bundle: URL, directory: URL) async throws {
    let transport = LiveFilmStudioTransport(cli: FilmStudioCLI(bundle: bundle), directory: directory)
    try transport.checkCompositionFiles()
    let client = FilmStudioClient(transport: transport)
    var step = WorkflowStepDefinition(kind: .generateVideo, durationSeconds: 2, aspectRatio: "16:9")
    step.agentMotion = true
    step.renderSettings = FilmRenderSettings(shortEdge: 720, fps: 24)
    let design = MotionDesignSession(try FilmStudioComposition(step: step, text: "Several files"), filmStudio: client,
                                     filmID: nil, audio: [], visuals: [], concept: nil, model: "director")
    await design.begin()
    _ = try await design.write(project)
    let clip = await design.clip!
    check(MotionSource.body(try await client.composition(clip).source) == (await design.code))
    let city = "src/scenes/City.tsx", body = "{/* \(todo): City */}"
    for (code, expected) in [("<div>", "closing tag"), ("{missing.x}", "missing"), ("<svg><path d=\"M0 0L9 9\" pathLength={1} /></svg>", "pathLength")] {
      let error = await isRejected { try await design.edit([.init(path: city, old: body, new: code)]) }
      print("Renderer error:", error ?? "none")
      precondition(error?.contains(expected) == true && error?.contains(".d.ts") == false && error?.contains("../../") == false)
      // Film Studio has the working version again, while the agent repairs its own.
      check(MotionFiles(try await client.composition(clip).source).sources[city]?.contains(todo) == true)
      _ = try await design.edit([.init(path: city, old: code, new: body)])
    }
    _ = try await design.write([.init(path: "src/extra.ts", source: "export const extra = 1;")])
    _ = try await design.write([], deleting: ["src/extra.ts"])
    _ = try await design.edit([.init(path: city, old: body, new: "<div>City</div>"), .init(path: "src/scenes/Sun.tsx", old: "{/* \(todo): Sun */}", new: "")])
    await design.end()
    let saved = try await client.composition(clip)
    precondition(MotionFiles(saved.source).paths == [MotionFiles.entry, city, "src/scenes/Sun.tsx", "src/theme.ts"])
    check(await design.unfinished == nil)
    let output = try await client.render(await design.composition, video: clip, audio: [])
    let image = try await AVAssetImageGenerator(asset: AVURLAsset(url: output.localFileURL!)).image(at: .zero).image
    let pixel = NSBitmapImageRep(cgImage: image).colorAt(x: 1000, y: 600)!.usingColorSpace(.sRGB)!
    precondition(abs(pixel.greenComponent - 0.9) < 0.06 && abs(pixel.redComponent - 0.4) < 0.08, "The scene uses the color from theme.ts: \(pixel)")
    print("PASS: Film Studio saved, checked, repaired and exported a film in several files")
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
    try design.setLook(look)
    // The shared components render on their own before there is a clip.
    try film.applyDraft(design.source, cuts: [], visuals: [])
    var clip = try await client.stage(film, filmID: nil)
    try await client.checkComposition(clip)
    for number in 1...film.sectionCount {
      let color = String(format: "#%02x3456", 20 * number)
      try design.append(sharedBody(number, corner: color))
    }
    try film.applyDraft(design.source, cuts: [], visuals: [])
    clip = try await client.stage(film, filmID: nil, replacing: clip)
    try await client.checkComposition(clip, frames: 9072..<10080)
    // The subject and backdrop carry on across a join, while the clip itself changes.
    let join = film.sectionSeconds(1).lowerBound * film.fps
    let sides = try await client.frames(of: clip, fps: film.fps, count: 2, numbers: [join - 1, join])
    precondition(sides.count == 2)
    func color(_ frame: FilmFrame, _ x: Double, _ y: Double) -> [Double] {
      let image = NSBitmapImageRep(cgImage: frame.image)
      let pixel = image.colorAt(x: Int(x * Double(frame.image.width)), y: Int(y * Double(frame.image.height)))!.usingColorSpace(.sRGB)!
      return [pixel.redComponent, pixel.greenComponent, pixel.blueComponent]
    }
    func distance(_ x: Double, _ y: Double) -> Double {
      zip(color(sides[0], x, y), color(sides[1], x, y)).map { abs($0 - $1) }.max()!
    }
    precondition(distance(0.5, 0.5) < 0.02 && distance(0.9, 0.9) < 0.02, "The subject or backdrop jumps at a join")
    precondition(distance(0.03, 0.05) > 0.05, "Both frames show the same clip")
    precondition(color(sides[1], 0.5, 0.5)[0] > 0.9 && color(sides[1], 0.9, 0.9)[0] < 0.5, "The shared subject is missing")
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

  /// The file every clip of a long film imports.
  static let look = """
    ```tsx
    export const palette = {background: '#101828', ink: '#ffffff', courier: '#ff8844'};
    export const fonts = {title: {fontFamily: "'Helvetica Neue', sans-serif", fontSize: 64, fontWeight: 700}};
    export const Backdrop = () => {
      const frame = useCurrentFrame();
      const drift = interpolate(frame, [0, 10080], [0, 200], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp'});
      return <AbsoluteFill style={{backgroundColor: palette.background}}>
        <div style={{position: 'absolute', left: drift, top: 300, width: 40, height: 40, backgroundColor: palette.ink}} />
      </AbsoluteFill>;
    };
    // Courier: 200 x 200 at scale 1.
    export const Courier = ({x = 640, y = 360, scale = 1}: {x?: number; y?: number; scale?: number}) =>
      <div style={{position: 'absolute', left: x - 100 * scale, top: y - 100 * scale, width: 200 * scale, height: 200 * scale, backgroundColor: palette.courier}} />;
    ```
    """

  static func sharedBody(_ number: Int, corner: String = "#123456") -> String {
    """
    // Chapter \(number)
    const frame = useCurrentFrame();
    return <AbsoluteFill><div style={{position:'absolute',left:0,top:0,width:80,height:80,backgroundColor:'\(corner)'}}>Chapter \(number)</div><Courier /><div style={{position:'absolute',left:100,top:frame%2,color:palette.ink}}>\(number)</div></AbsoluteFill>;
    """
  }

  /// Clips are drawn in separate requests, so each one gets the shared file and the clip before it.
  private static func verifyContinuity(_ film: FilmStudioComposition) throws {
    var design = MotionSections(film: film, visuals: [], audio: [], concept: "Paper city")
    precondition(design.lookPrompt.contains("Topic 01") && design.lookPrompt.contains("Topic 10") && design.lookPrompt.contains("Paper city"))
    func rejects(_ reason: String, _ change: (inout MotionSections) throws -> Void) {
      var copy = design
      do {
        try change(&copy)
        preconditionFailure("Accepted: \(reason)")
      } catch FilmStudioError.invalidComposition(let problem) {
        precondition(problem.contains(reason), problem)
        precondition(copy.look == design.look && copy.bodies == design.bodies)
      } catch { preconditionFailure("\(error)") }
    }
    rejects("Backdrop") { try $0.setLook(look.replacingOccurrences(of: "const Backdrop", with: "const Sky")) }
    rejects("Sequence is already in use") { try $0.setLook(look.replacingOccurrences(of: "const Courier", with: "const Sequence")) }
    rejects("without imports") { try $0.setLook("import React from 'react';\n" + look.replacingOccurrences(of: "```tsx\n", with: "```tsx\nimport React from 'react';\n")) }

    try design.setLook(look)
    let sheet = MotionFiles(design.source)
    precondition(sheet.paths == [MotionFiles.entry, MotionSections.lookPath])
    precondition(sheet.sources[MotionFiles.entry]!.contains("<Backdrop />\n  <Courier />"))
    precondition(design.prompt.contains("This clip opens the film") && design.prompt.contains("courier: '#ff8844'"))

    rejects("shared palette") { try $0.append(clipBody(1)) }
    rejects("transparent") { try $0.append(sharedBody(1).replacingOccurrences(of: "<AbsoluteFill>", with: "<AbsoluteFill style={{backgroundColor:palette.ink}}>")) }
    rejects("transparent") { try $0.append(sharedBody(1).replacingOccurrences(of: "<Courier />", with: "<Backdrop /><Courier />")) }
    for number in 1...film.sectionCount {
      try design.append(sharedBody(number))
      guard !design.complete else { break }
      // The whole previous clip, not only its first line. Older ones stay a summary.
      precondition(design.prompt.contains(sharedBody(number)) && design.prompt.contains("final local frame 1259"))
      precondition(number == 1 || !design.prompt.contains(sharedBody(number - 1)))
      precondition(design.prompt.contains(number + 1 < film.sectionCount ? "Never fade out" : "This clip ends the film"))
    }
    let files = MotionFiles(design.source)
    let entry = files.sources[MotionFiles.entry]!
    precondition(entry.components(separatedBy: "<Backdrop />").count == 2 && !entry.contains("<Courier"))
    precondition(files.sources["src/clips/Clip10.tsx"]!.contains("import {palette, fonts, Backdrop, Courier} from '../theme';"))
    var combined = film
    try combined.applyDraft(design.source, cuts: [], visuals: [])
    print("PASS: shared look, backdrop and closing-pose handoff between clips")
  }

  @MainActor private static func verifySections(_ model: ModelRef) async throws {
    var step = WorkflowStepDefinition(kind: .generateVideo, modelRef: model, durationSeconds: 420, aspectRatio: "16:9")
    step.agentMotion = true
    step.videoLength = .custom
    let script = (1...10).map { "Topic \(String(format: "%02d", $0))." }.joined(separator: " ")
    let film = try FilmStudioComposition(step: step, text: script)
    precondition(film.sectionCount == 10)
    try verifyContinuity(film)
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
      let looks = Mutex(0)
      let review: MotionDesigner = { session, turn, _ in
        precondition(turn.sheets.count == 7 && turn.prompt.contains("<Clip10 />"))
        precondition(turn.prompt.contains("must play as one continuous film") && turn.prompt.contains("// @file src/theme.tsx"))
        let samples = await transport.reviewSamples
        precondition(samples.count == 1 && samples[0].count == 60)
        for i in 0..<10 {
          let span = (i * 412 / 10 * 30)..<((i + 1) * 412 / 10 * 30)
          precondition(samples[0].filter(span.contains).count == 6)
          precondition(i == 0 || samples[0].contains(span.lowerBound), "Review the opening pose after every join")
          precondition(samples[0].contains(span.upperBound - (i == 9 ? 60 : 1)), "Review the closing pose in every clip")
        }
        reviews.withLock { $0 += 1 }
        return .init(text: "Done")
      }
      let executor = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport), textGenerator: { prompt, _ in
        if prompt.contains("before any picture is made") {
          precondition(prompt.contains("Aim for about 420 seconds") && prompt.contains("flexible target"))
          plans.withLock { $0 += 1 }
          return (#"{"concept":"Paper city","durationSeconds":412}"#, "director", nil)
        }
        if prompt.contains("You are the art director") {
          // A mistake in the shared file is found before any clip uses it.
          guard looks.withLock({ $0 += 1; return $0 }) > 1 else {
            return (look.replacingOccurrences(of: "return <AbsoluteFill", with: "const line = <path pathLength={1} />;\n  return <AbsoluteFill"), "director", nil)
          }
          precondition(prompt.contains("unsupported-svg-attribute: pathLength") && calls.withLock { $0.isEmpty })
          return ("<<<<<<< SEARCH\n  const line = <path pathLength={1} />;\n=======\n>>>>>>> REPLACE", "director", nil)
        }
        precondition(prompt.contains("courier: '#ff8844'"), "Every clip gets the shared file")
        guard let match = prompt.firstMatch(of: /Design clip (\d+) of 10/), let number = Int(match.1) else {
          preconditionFailure("Never request a second full-length design")
        }
        let count = calls.withLock { $0.append(number); return $0.count }
        if count == 3 { throw APIError.http(0, "Disconnected") }
        if count == 2 { return (sharedBody(1), "director", nil) }
        if number == 4 {
          // The renderer's error is fixed with an edit to the clip, not another complete clip.
          guard prompt.contains("Problem:") else {
            return (sharedBody(4).replacingOccurrences(of: "<Courier />", with: "<svg><path pathLength={1} /></svg><Courier />"), "director", nil)
          }
          precondition(prompt.contains("unsupported-svg-attribute: pathLength") && prompt.contains("<path pathLength={1} />"))
          precondition(prompt.contains("<<<<<<< SEARCH") && !prompt.contains("return the complete corrected reply"))
          let line = "</div><svg><path"
          return ("<<<<<<< SEARCH\n\(line) pathLength={1}\n=======\n\(line)\n>>>>>>> REPLACE", "director", nil)
        }
        return (sharedBody(number), "director", 0.01)
      }, motionDesigner: withReview ? review : nil, imageGenerator: { _, _, _ in nil })
      let input = StepExecutionInput(runID: UUID(), draftID: UUID(), originalText: script, upstreamText: script,
        step: step, upstreamReferences: [], upstreamMediaIDs: [], existingFilmID: nil, existingItemID: nil, existingJobID: nil)
      do {
        _ = try await executor.execute(input)
        preconditionFailure("The interrupted clip should be resumable")
      } catch APIError.http {}
      let output = try await executor.execute(input)
      precondition(output.mediaAssets.last?.filmStudioAssetID == "remotion:item")
      precondition(calls.withLock { $0 } == [1, 2, 2, 2, 3, 4] + Array(4...10))
      let saved = await transport.compositions["item"]?["compositionSource"]
      precondition(saved?.contains("<svg><path /></svg>") == true && saved?.contains("pathLength") == false)
      precondition(plans.withLock { $0 } == 1 && step.videoSeconds == 420)
      precondition(looks.withLock { $0 } == 2, "A retry keeps the shared look")
      precondition(saved?.contains("// @file src/theme.tsx") == true)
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
    let sourceOnly = AgentFilmTransport(film: FilmFixture.film)
    await sourceOnly.setRejectFrame(false)
    let calls = Mutex(0)
    let (engine, job, _) = try run(tempDir, sourceOnly, text: text) { session, turn, _ in
      switch calls.withLock({ $0 += 1; return $0 }) {
      case 1: _ = try await session.write(sample)
      case 2:
        precondition(!turn.sheets.isEmpty)
        return nil
      case 3:
        precondition(turn.sheets.isEmpty && turn.prompt.contains("Check occlusion") && turn.prompt.contains("Current src/Composition.tsx"))
      default: preconditionFailure("The source-only check runs once")
      }
      return .init(text: "Done")
    }
    _ = try await engine.execute(run: job, originalText: "Draft", storageHealth: .persistent)
    precondition(job.status == .completed && calls.withLock { $0 } == 3)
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
