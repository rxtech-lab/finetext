import Foundation
import Synchronization

/// Film Studio opens a project in one process at a time and refuses a second one immediately.
enum FilmLockTests {
  /// Holds a real advisory lock like the CLI, and fails instead of waiting.
  private static func open(_ film: URL, for duration: Duration = .milliseconds(10)) async throws {
    let fd = Darwin.open(film.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    precondition(fd >= 0)
    defer { Darwin.close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw FilmStudioError.filmLocked }
    try await Task.sleep(for: duration)
  }

  /// A project that is still open elsewhere when frames are checked.
  private struct LockedTransport: FilmStudioTransport {
    func isInstalled() -> Bool { true }
    func models(for capability: FilmModelCapability, refresh: Bool) async throws -> [FilmGenerationModel] { [] }
    func setVolume(_ volume: Double, of sourceID: String, sequence: String, film: String) async throws {
      throw FilmStudioError.filmLocked
    }
    func callTool(name: String, arguments: [String: any Sendable]) async throws -> [String: String] {
      switch name {
      case "film_list": return ["id": "film", "path": NSTemporaryDirectory()]
      case "sequence_create": return ["id": "sequence"]
      case "sequence_add_clip": return [:]
      case "sequence_render": preconditionFailure("Never export with the music at full volume")
      default: throw FilmStudioError.filmLocked
      }
    }
  }

  private static func isLocked(_ action: () async throws -> Void) async -> Bool {
    do { try await action() } catch FilmStudioError.filmLocked { return true } catch {}
    return false
  }

  static func verify(tempDir: URL) async throws {
    if let bundle = ProcessInfo.processInfo.environment["FINETEXT_RENDER_CLI"] {
      try await verifyCLI(bundle: URL(fileURLWithPath: bundle), directory: tempDir)
    }
    let sessions = FilmSessions()
    let film = tempDir.appending(path: "shared.core.lock")

    // Parallel branches use the same film, whatever the case of its ID. None may fail or need a retry.
    try await withThrowingTaskGroup(of: Void.self) { group in
      for branch in 0..<8 {
        group.addTask {
          for _ in 0..<3 {
            try await sessions.run(branch.isMultiple(of: 2) ? "FILM" : "film", retryingAfter: []) { try await open(film) }
          }
        }
      }
      try await group.waitForAll()
    }

    // Another film doesn't wait: each side only finishes once the other has started.
    let (startedA, signalA) = AsyncStream<Void>.makeStream(), (startedB, signalB) = AsyncStream<Void>.makeStream()
    async let first: Void = sessions.run("a") { signalA.finish(); for await _ in startedB {} }
    async let second: Void = sessions.run("b") { signalB.finish(); for await _ in startedA {} }
    _ = try await (first, second)

    // Another app closes the film after a moment.
    let attempts = Mutex(0)
    try await sessions.run("film", retryingAfter: [.milliseconds(1), .milliseconds(1)]) {
      if attempts.withLock({ $0 += 1; return $0 }) < 3 { throw FilmStudioError.filmLocked }
    }
    precondition(attempts.withLock { $0 } == 3)

    // It stays open. The step fails with a message people can act on, and the next one can still run.
    let locked = await isLocked { try await sessions.run("film", retryingAfter: [.milliseconds(1)]) { throw FilmStudioError.filmLocked } }
    precondition(locked && FilmStudioError.filmLocked.localizedDescription.contains("in use by another app"))
    // Other failures may follow an edit or a paid request, so they never run twice.
    let calls = Mutex(0)
    do {
      try await sessions.run("film", retryingAfter: [.milliseconds(1)]) {
        calls.withLock { $0 += 1 }
        throw FilmStudioError.toolError("Out of credits")
      }
      preconditionFailure("Expected the error")
    } catch FilmStudioError.toolError {}
    precondition(calls.withLock { $0 } == 1)

    // Stop ends the wait and frees the film.
    let waiting = Task { try await sessions.run("film", retryingAfter: [.seconds(600)]) { throw FilmStudioError.filmLocked } }
    try await Task.sleep(for: .milliseconds(20))
    waiting.cancel()
    do {
      try await waiting.value
      preconditionFailure("Stop must end the wait")
    } catch is CancellationError {}
    try await sessions.run("film") {}

    // A lock isn't a mistake in the animation, so the agent is never asked to repair it.
    let client = FilmStudioClient(transport: LockedTransport(), renderQueue: LocalVideoRenderQueue())
    let video = FilmStudioClip(kind: .video, filmID: "film", sourceID: "remotion:item", duration: 10)
    let check = await isLocked { try await client.checkComposition(video) }
    precondition(check)

    // Music that can't be lowered stops the export.
    let step = WorkflowStepDefinition(kind: .generateVideo, instructions: "Fade in", durationSeconds: 10, aspectRatio: "16:9")
    let composition = try FilmStudioComposition(step: step, text: "FineText")
    let audio = [FilmStudioClip(kind: .narration, filmID: "film", sourceID: "narration:take", duration: 10),
                 FilmStudioClip(kind: .music, filmID: "film", sourceID: "music:take", duration: 10)]
    let mix = await isLocked { _ = try await client.render(composition, video: video, audio: audio) }
    precondition(mix)
    print("PASS: parallel steps take turns with a film, brief outside locks are retried, and locks are reported as locks")
  }

  /// The same with a signed CLI and a disposable project: a lock held elsewhere, then branches that overlap.
  static func verifyCLI(bundle: URL, directory: URL) async throws {
    let transport = LiveFilmStudioTransport(cli: FilmStudioCLI(bundle: bundle), directory: directory)
    let film = try await transport.callTool(name: "film_create", arguments: ["name": "Locks"])
    let id = film["id"]!
    let lock = Darwin.open(film["path"]! + "/.core.lock", O_RDWR | O_CLOEXEC)
    precondition(lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) == 0)
    let release = Task {
      try await Task.sleep(for: .seconds(2))
      Darwin.close(lock)
    }
    _ = try await transport.callTool(name: "footage_create", arguments: ["film": id, "kind": "remotion", "name": "Waited"])
    try await release.value
    let items = try await withThrowingTaskGroup(of: String?.self) { group in
      for branch in 0..<6 {
        group.addTask {
          try await transport.callTool(name: "footage_create", arguments: ["film": id, "kind": "remotion", "name": "Branch \(branch)"])["id"]
        }
      }
      return try await group.reduce(into: Set<String>()) { if let item = $1 { $0.insert(item) } }
    }
    precondition(items.count == 6)
    print("PASS: Film Studio CLI waits for another app, then runs overlapping branches on one film")
  }
}
