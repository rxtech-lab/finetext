import Foundation

@MainActor enum DraftAutosaveTests {
  static func run() async throws {
    var writes = 0
    var failure: Error?
    let autosave = DraftAutosave(delay: .milliseconds(60)) {
      if let failure { throw failure }
      writes += 1
    }
    var reported = 0
    autosave.onFailure = { _ in reported += 1 }
    autosave.flush()
    precondition(writes == 0 && !autosave.needsSave)

    // A burst of typing is one save.
    for _ in 0..<5 { autosave.schedule() }
    precondition(writes == 0 && autosave.needsSave)
    try await Task.sleep(for: .milliseconds(400))
    precondition(writes == 1 && !autosave.needsSave)

    // Quitting saves right away and leaves nothing to run later.
    autosave.schedule()
    autosave.flush()
    precondition(writes == 2 && !autosave.needsSave)
    try await Task.sleep(for: .milliseconds(400))
    precondition(writes == 2)

    // A failed save is reported once, and the next flush tries it again.
    failure = CocoaError(.fileWriteOutOfSpace)
    autosave.schedule()
    try await Task.sleep(for: .milliseconds(400))
    precondition(reported == 1 && autosave.needsSave)
    failure = nil
    autosave.flush()
    precondition(writes == 3 && reported == 1 && !autosave.needsSave)
    print("✓ Draft auto save")
  }
}
