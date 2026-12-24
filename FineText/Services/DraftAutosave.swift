import Foundation

/// Saves drafts shortly after the last change. The workspace owns it, so switching drafts
/// or closing the window never drops a pending save.
@MainActor final class DraftAutosave {
  /// Stays true after a failed save, so the next edit or flush tries again.
  private(set) var needsSave = false
  /// Saves in the background have no caller to report to.
  var onFailure: ((Error) -> Void)?
  private var pending: Task<Void, Never>?
  private let delay: Duration
  private let write: () throws -> Void

  init(delay: Duration = .milliseconds(700), write: @escaping () throws -> Void) {
    self.delay = delay
    self.write = write
  }

  func schedule() {
    needsSave = true
    pending?.cancel()
    pending = Task { [weak self, delay] in
      try? await Task.sleep(for: delay)
      if !Task.isCancelled { self?.flush() }
    }
  }

  /// Writes now, including anything still waiting.
  func save() throws {
    pending?.cancel()
    pending = nil
    needsSave = true
    try write()
    needsSave = false
  }

  /// Saves waiting or failed changes. Also runs before the app leaves the foreground or quits.
  func flush() {
    guard needsSave else { return }
    do { try save() } catch { onFailure?(error) }
  }
}
