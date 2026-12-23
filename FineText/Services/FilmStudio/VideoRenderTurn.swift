import Foundation

/// The agent's tool request only submits an export. The chat owns it until Film Studio
/// has closed the project, even if the model disconnects after submitting the request.
@MainActor final class VideoRenderTurn {
  private var export: Task<String, Error>?
  private var closed = false
  private var busy = false

  var submitted: Bool { export != nil }

  /// A tool server can dispatch several calls at once, or deliver a late call after Stop.
  func beginTool() -> Bool {
    guard !busy, !closed, !submitted else { return false }
    busy = true
    return true
  }

  func endTool() { busy = false }

  func submit(_ operation: @escaping @MainActor () async throws -> String) throws {
    guard !closed else { throw CancellationError() }
    guard !submitted else { return }
    export = Task { try await operation() }
  }

  func cancel() {
    closed = true
    export?.cancel()
  }

  func finish() async throws -> String? {
    closed = true
    guard let export else { return nil }
    return try await withTaskCancellationHandler {
      try await export.value
    } onCancel: {
      export.cancel()
    }
  }
}
