import Foundation
import Observation

/// Live conversation between a flow step and its model or agent, kept while the app is open.
@MainActor @Observable final class AgentActivity {
  static let shared = AgentActivity()

  struct Key: Hashable, Sendable {
    let runID: UUID
    let stepID: UUID
  }

  enum Tool: Sendable { case scriptAndScore, motionDesign }
  enum ToolState: Sendable { case running, completed, retried, failed, cancelled }

  struct Entry: Identifiable {
    enum Kind: Equatable {
      case request, reply, status, problem
      case tool(Tool, attempt: Int, state: ToolState)
    }
    let id = UUID()
    var kind: Kind
    var title: String
    var text: String
    var streaming = false
    let date = Date.now
    var productionNotes: FilmProductionPlan?

    /// Show the fields that arrived, even when a missing track triggers a retry.
    var productionPlan: FilmProductionPlan? {
      guard kind == .reply, !streaming else { return nil }
      let source = text.trimmed
      guard source.hasPrefix("{") || source.hasPrefix("```json") || source.hasPrefix("```\n"),
            let plan = try? FilmProductionPlan.parse(source, narration: false, music: false),
            [plan.concept, plan.narration, plan.voice, plan.music].contains(where: { $0?.trimmed.isEmpty == false })
      else { return nil }
      return plan
    }
  }

  /// The step the current task is working for. Set by the engine around each step.
  @TaskLocal static var current: Key?

  private(set) var logs: [Key: [Entry]] = [:]
  private(set) var live: Set<Key> = []

  func entries(for key: Key) -> [Entry] { logs[key] ?? [] }
  func isLive(_ key: Key) -> Bool { live.contains(key) }

  func begin(_ key: Key) {
    logs[key] = []
    live.insert(key)
  }

  func end(_ key: Key) {
    live.remove(key)
    guard var entries = logs[key] else { return }
    for index in entries.indices { entries[index].streaming = false }
    logs[key] = entries
  }

  static func note(_ text: String, kind: Entry.Kind = .status) async {
    guard let key = current else { return }
    await MainActor.run { shared.append(Entry(kind: kind, title: "", text: text), to: key) }
  }

  // MARK: - Film tools

  func startTool(_ tool: Tool, attempt: Int, model: String) -> (Key, UUID)? {
    guard let key = Self.current, live.contains(key) else { return nil }
    let entry = Entry(kind: .tool(tool, attempt: attempt, state: .running), title: model, text: "")
    append(entry, to: key)
    return (key, entry.id)
  }

  func finishTool(_ call: (Key, UUID)?, state: ToolState, plan: FilmProductionPlan? = nil) {
    update(call) { entry in
      guard case let .tool(tool, attempt, _) = entry.kind else { return }
      entry.kind = .tool(tool, attempt: attempt, state: state)
      entry.productionNotes = plan
      entry.productionNotes?.narration = nil
    }
  }

  // MARK: - Requests

  /// Records the prompt and opens a reply that fills in as tokens arrive. Returns nil outside a flow step.
  func request(_ prompt: String, model: String) -> (Key, UUID)? {
    guard let key = Self.current, live.contains(key) else { return nil }
    append(Entry(kind: .request, title: "Request", text: prompt), to: key)
    let reply = Entry(kind: .reply, title: model, text: "", streaming: true)
    append(reply, to: key)
    return (key, reply.id)
  }

  func stream(_ delta: String, into reply: (Key, UUID)?) {
    update(reply) { $0.text += delta }
  }

  func finish(_ reply: (Key, UUID)?, text: String?, error: Error? = nil) {
    update(reply) { entry in
      entry.streaming = false
      if let text, !text.isEmpty { entry.text = text }
      if let error, entry.text.isEmpty { entry.text = error.localizedDescription }
    }
  }

  private func update(_ reply: (Key, UUID)?, _ change: (inout Entry) -> Void) {
    guard let (key, id) = reply, var entries = logs[key],
          let index = entries.firstIndex(where: { $0.id == id }) else { return }
    change(&entries[index])
    logs[key] = entries
  }

  private func append(_ entry: Entry, to key: Key) {
    logs[key, default: []].append(entry)
  }
}
