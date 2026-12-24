import Foundation
import SwiftData
import Synchronization

/// Narration recorded in parts and music that follows the chapters.
enum SoundtrackTests {
  @MainActor static func verify(tempDir: URL, text: ModelRef) async throws {
    try verifyChunks()
    try verifyPlan()
    try await verifyScore()
    try await verifyFilm(tempDir: tempDir, text: text)
  }

  static func verifyChunks() throws {
    precondition(FilmNarration.chunks(" Draft ") == [" Draft "], "A script that fits is spoken as written")
    let english = (1...60).map { "Sentence \($0) grew 3.5 percent in the U.S. last year." }.joined(separator: " ")
    let chinese = String(repeating: "这座城市每天都在改变。", count: 90)
    let unbroken = String(repeating: "word ", count: 500)
    let paragraphs = Array(repeating: String(repeating: "A short line. ", count: 40), count: 4).joined(separator: "\n\n")
    for script in [english, chinese, unbroken, paragraphs] {
      let chunks = FilmNarration.chunks(script)
      precondition(chunks.count > 1 && chunks.allSatisfy { !$0.isEmpty && $0.utf8.count <= FilmNarration.chunkBytes * 9 / 8 })
      func letters(_ text: String) -> String { text.filter { !$0.isWhitespace } }
      precondition(letters(chunks.joined()) == letters(script), "Every word is spoken once")
    }
    precondition(FilmNarration.chunks(english).allSatisfy { $0.hasPrefix("Sentence") && $0.hasSuffix("year.") })
    precondition(FilmNarration.chunks(chinese).allSatisfy { $0.hasSuffix("。") })
    precondition(FilmNarration.chunks(paragraphs).count == 4, "Prefer paragraph breaks")
    print("PASS: long scripts split at sentences and paragraphs without losing words")
  }

  static func verifyPlan() throws {
    func plan(_ chapters: String) throws -> FilmProductionPlan {
      try FilmProductionPlan.parse(#"{"chapters":[\#(chapters)]}"#, narration: true, music: true)
    }
    func chapter(_ n: Int, _ rest: String) -> String { #"{"title":"T\#(n)","narration":"Words \#(n).",\#(rest)}"# }
    let themed = try plan([chapter(1, #""music":"Piano""#), chapter(2, #""music":"Drums","reuseMusic":1"#),
                           chapter(3, #""music":"Strings","reuseMusic":null"#), chapter(4, #""reuseMusic":1"#),
                           chapter(5, #""reuseMusic":2"#), chapter(6, #""music":"Finale","reuseMusic":9"#)].joined(separator: ","))
    precondition(themed.narration?.hasPrefix("Words 1.\n\nWords 2.") == true && themed.music?.contains("4. T4: Theme from chapter 1") == true)
    let score = themed.score(seconds: 120)
    // Chapter 2 would play the same music twice in a row, and chapter 6 names a chapter that doesn't exist.
    precondition(score.map(\.reuse) == [nil, nil, nil, 0, 1, nil])
    precondition(score[0].start == 0 && score[1].start == 20 && score[5].end == 120)
    let three = try plan([chapter(1, #""music":"A""#), chapter(2, #""music":"B""#), chapter(3, #""music":"C","reuseMusic":1"#),
                          chapter(4, #""reuseMusic":2"#)].joined(separator: ",")).score(seconds: 100)
    precondition(three.map(\.reuse) == [nil, nil, 0, nil] && three[3].prompt.hasPrefix("B\n"), "Most chapters need new music")
    for bad in [chapter(1, #""music":"""#), chapter(1, #""reuseMusic":1"#), #"{"music":"Piano"}"#] {
      do {
        _ = try plan(bad)
        preconditionFailure("An incomplete chapter must go back to the agent")
      } catch FilmStudioError.invalidComposition {}
    }
    let single = try FilmProductionPlan.parse(#"{"narration":"Hi","music":"Piano"}"#, narration: true, music: true)
    precondition(single.score(seconds: 30).map(\.prompt) == ["Piano"])

    func cues(_ ends: [Double]) -> [FilmScoreCue] {
      FilmScoreCue.cues(zip([0] + ends, ends).enumerated().map { .init(prompt: "P\($0)", start: $1.0, end: $1.1) })
    }
    let long = cues([170, 175, 220])
    precondition(long.map(\.chapter) == [0, 0, 0, 0, 2] && long[3].end == 175 && long[4].start == 175)
    precondition(Set(long.map(\.prompt)).count == 5 && long.allSatisfy { $0.end - $0.start <= FilmScoreCue.longest })
    precondition(cues([5, 40]).map(\.chapter) == [1] && cues([5, 40])[0].start == 0)
    precondition(cues([5]).count == 1)
    print("PASS: chapter plans, deliberate theme reuse and takes for long chapters")
  }

  static func verifyScore() async throws {
    func compose(_ chapters: [FilmScoreChapter]) async throws -> (FilmStudioClient.Soundtrack, AgentFilmTransport) {
      let transport = AgentFilmTransport(film: FilmFixture.film)
      await transport.setNumbersTakes(true)
      return (try await FilmStudioClient(transport: transport).composeScore(filmID: "film", chapters: chapters), transport)
    }
    func neverRepeats(_ clip: FilmStudioClip) -> Bool { zip(clip.parts, clip.parts.dropFirst()).allSatisfy { $0.source != $1.source } }
    // The seven-minute film that used to loop one take eight times.
    let (film, transport) = try await compose([.init(prompt: "Calm", start: 0, end: 420)])
    precondition(film.takes.count == 8 && Set(film.clip.parts.map(\.source)).count == 8 && film.clip.duration == 420)
    let prompts = await transport.musicPrompts
    precondition(Set(prompts).count == 8)
    let placed = film.clip.placements(through: 420, fps: 30)
    precondition(zip(placed, placed.dropFirst()).allSatisfy { abs($0.start + $0.duration - $1.start) < 0.0001 })
    let (themed, _) = try await compose([.init(prompt: "A", start: 0, end: 40), .init(prompt: "B", start: 40, end: 80), .init(prompt: "A", reuse: 0, start: 80, end: 120)])
    precondition(themed.clip.parts.map(\.source) == ["music:take-1", "music:take-2", "music:take-1"] && themed.takes.count == 2)
    let (epic, _) = try await compose([.init(prompt: "Epic", start: 0, end: 3600)])
    precondition(epic.takes.count == FilmScoreCue.maxTakes && neverRepeats(epic.clip) && abs(epic.clip.duration! - 3600) < 0.001)
    let extended = themed.clip.extended(to: 130)
    precondition(extended.duration == 130 && themed.clip.extended(to: 500).duration == 140 && extended.parts.count == 3)
    print("PASS: long scores never loop, themes return only on request and paid takes are bounded")
  }

  @MainActor static func verifyFilm(tempDir: URL, text: ModelRef) async throws {
    let long = (1...30).map { "Fact \($0) about the harbor is worth hearing." }.joined(separator: " ")
    let plan: [String: Any] = ["concept": "Harbor", "voice": "Calm", "chapters": [
      ["title": "Dawn", "narration": "The harbor wakes.", "music": "Soft piano"],
      ["title": "Work", "narration": long, "music": "Busy marimba"],
      ["title": "Storm", "narration": "Then the wind turns.", "music": "Low strings"],
      ["title": "Home", "narration": "The boats return.", "music": "Soft piano", "reuseMusic": 1],
    ]]
    let reply = String(decoding: try JSONSerialization.data(withJSONObject: plan), as: UTF8.self)
    let transport = AgentFilmTransport(film: FilmFixture.film)
    await transport.setNumbersTakes(true)
    await transport.setRejectFrame(false)
    let plans = Mutex(0)
    let sample = StudioWorkflowTests.motionSample
    let executor = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport), textGenerator: { prompt, _ in
      if prompt.contains("before any picture is made") {
        precondition(prompt.contains("Divide the film into chapters") && prompt.contains("reuseMusic"))
        plans.withLock { $0 += 1 }
        return (reply, "director", nil)
      }
      precondition(prompt.contains("From 45.9s: Low strings") && prompt.contains("The boats return."))
      return (sample, "director", nil)
    }, imageGenerator: { _, _, _ in nil })
    let store = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    let context = store.container.mainContext
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: tempDir)
    let draft = ContentDraft(title: "Harbor", originalText: "Draft", enabledPlatforms: [.youtube])
    context.insert(draft)
    var motion = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, modelRef: text, durationSeconds: 30, aspectRatio: "16:9")
    motion.videoLength = .short
    motion.agentMotion = true
    motion.motionNarration = true
    motion.motionMusic = true
    motion.renderSettings = FilmRenderSettings(exportCaptions: true)
    let compose = WorkflowStepDefinition(kind: .compose, branchPlatform: .youtube, orderIndex: 1)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: [motion, compose])

    // The second piece of music fails. A retry pays only for what is missing.
    await transport.setFailTake("music:take-2")
    _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent)
    precondition(run.result(for: motion.id)?.state == .failed)
    await transport.setFailTake(nil)
    _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent, scope: .failedOnly)
    precondition(run.status == .completed && plans.withLock { $0 } == 1)
    let generated = await transport.generated
    precondition(generated.prefix(5).allSatisfy { $0 == "narration_generate" } && generated.dropFirst(5).elementsEqual(["music_generate", "music_generate", "music_generate"]))

    let scripts = await transport.scripts, music = await transport.musicPrompts
    precondition(scripts.count == 5 && scripts.dropFirst().dropLast(2).joined(separator: " ") == long)
    precondition(Array(music.suffix(2)) == ["Busy marimba", "Low strings"])
    // Each take is 15s with a short pause between them. Music changes where the chapters start.
    let clips = await transport.placed.suffix(10)
    let voices = clips.filter { $0.source.hasPrefix("narration:") }, scores = clips.filter { $0.source.hasPrefix("music:") }
    precondition(voices.map(\.source) == (1...5).map { "narration:take-\($0)" })
    precondition(scores.map(\.source) == ["music:take-1", "music:take-2", "music:take-3", "music:take-1"])
    let opening = [0, 1, 3, 4].map { voices[$0].start }
    precondition(zip(opening, scores).allSatisfy { abs($0 - $1.start) < 0.02 }, "Music changes with the chapter")
    precondition(abs(scores[3].start + scores[3].duration - 78) < 0.001)
    let quiet = await transport.quieted
    precondition(quiet == ["music:take-1", "music:take-2", "music:take-3"])

    let result = run.result(for: motion.id)!
    var assets = try context.fetch(FetchDescriptor<MediaAsset>())
    let kinds: [MediaAssetKind] = result.outputMediaAssetIDs.compactMap { id in assets.first { $0.id == id }?.kind }
    let expected: [MediaAssetKind] = [.narration, .narration, .narration, .narration, .narration, .music, .music, .music, .video]
    precondition(kinds == expected)
    let saved = try engine.filmClips(for: result.outputMediaAssetIDs, run: run)
    precondition(saved.map(\.kind) == [.narration, .music, .video] && saved.map(\.assetIDs.count) == [5, 3, 1])
    precondition(saved[1].parts.count == 4 && !saved[1].loops && saved[1].parts.allSatisfy { $0.fileURL != nil })
    let srt = try String(contentsOf: assets.first { $0.id == result.outputMediaAssetIDs.last }!.captionURL(in: tempDir), encoding: .utf8)
    precondition(srt.contains("00:01:01,200 --> 00:01:16,200\nThe boats return.") && srt.contains("Fact 30 about"))

    // Removing one recording from the library keeps the arrangement of the rest.
    let last = assets.first { $0.id == result.outputMediaAssetIDs[7] }!
    context.delete(last)
    try context.save()
    assets = try context.fetch(FetchDescriptor<MediaAsset>())
    let kept = try engine.filmClips(for: result.outputMediaAssetIDs, run: run)
    precondition(kept[1].parts.map(\.source) == saved[1].parts.map(\.source) && !kept[1].loops)

    // A long script in a separate narration step is recorded in parts too, and Compose keeps them all.
    let speech = WorkflowStepDefinition(kind: .generateNarration, branchPlatform: .youtube)
    let spoken = try await executor.execute(StepExecutionInput(runID: UUID(), draftID: draft.id, originalText: long, upstreamText: long,
      step: speech, upstreamReferences: [], upstreamMediaIDs: [], filmClips: [], existingFilmID: "film", existingItemID: nil, existingJobID: nil))
    precondition(spoken.mediaAssets.count == 2 && spoken.mediaAssets.allSatisfy { $0.track.count == 2 } && spoken.text == long)
    print("PASS: chapter narration and music, retry without paying twice, captions, reload and separate narration steps")
  }
}
