import Foundation
import Observation

/// Live conversation between a flow step and its model or agent, kept while the app is open.
@MainActor @Observable final class AgentActivity {
  static let shared = AgentActivity()

  struct Key: Hashable, Sendable {
    let runID: UUID
    let stepID: UUID
  }

  enum Tool: Sendable { case scriptAndScore, motionDesign, motionEdit, cutaways }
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
    /// What the agent says this step does.
    var summary = ""
    /// Reasoning summary from the model, shown until it starts writing.
    var thinking = ""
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
  /// The tool card that shows the current request, in place of separate request and reply entries.
  @TaskLocal static var card: (Key, UUID)?

  private(set) var logs: [Key: [Entry]] = [:]
  private(set) var live: Set<Key> = []
  /// The film each step is making, for the live preview next to its chat.
  private(set) var previews: [Key: FilmPreview] = [:]

  func entries(for key: Key) -> [Entry] { logs[key] ?? [] }
  func isLive(_ key: Key) -> Bool { live.contains(key) }

  func begin(_ key: Key) {
    logs[key] = []
    previews[key] = nil
    live.insert(key)
  }

  func discard(_ key: Key) {
    live.remove(key)
    logs[key] = nil
    previews[key] = nil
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

  static func show(_ preview: FilmPreview) async {
    guard let key = current else { return }
    await MainActor.run { shared.previews[key] = preview }
  }

  // MARK: - Film tools

  func startTool(_ tool: Tool, attempt: Int, model: String, summary: String = "") -> (Key, UUID)? {
    guard let key = Self.current, live.contains(key) else { return nil }
    let entry = Entry(kind: .tool(tool, attempt: attempt, state: .running), title: model, text: "", summary: summary)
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
  /// Inside a tool card the reply streams into that card, and the prompt stays out of the chat.
  func request(_ prompt: String, model: String) -> (Key, UUID)? {
    if let card = Self.card {
      update(card) { entry in
        entry.title = model
        entry.text = ""
        entry.thinking = ""
        entry.streaming = true
      }
      return card
    }
    guard let key = Self.current, live.contains(key) else { return nil }
    append(Entry(kind: .request, title: "Request", text: prompt), to: key)
    let reply = Entry(kind: .reply, title: model, text: "", streaming: true)
    append(reply, to: key)
    return (key, reply.id)
  }

  /// Opens a reply between tool calls, without repeating the prompt in the chat.
  func openReply(model: String) -> (Key, UUID)? {
    guard let key = Self.current, live.contains(key) else { return nil }
    let reply = Entry(kind: .reply, title: model, text: "", streaming: true)
    append(reply, to: key)
    return (key, reply.id)
  }

  /// Ends a reply. One without text was only the wait before a tool call, so it is removed.
  func closeReply(_ reply: (Key, UUID)?) {
    finish(reply, text: nil)
    guard let (key, id) = reply else { return }
    logs[key]?.removeAll { $0.id == id && $0.text.trimmed.isEmpty }
  }

  func stream(_ delta: String, into reply: (Key, UUID)?) {
    update(reply) { $0.text += delta }
  }

  func think(_ delta: String, into reply: (Key, UUID)?) {
    update(reply) { $0.thinking += delta }
  }

  func finish(_ reply: (Key, UUID)?, text: String?, error: Error? = nil) {
    update(reply) { entry in
      entry.streaming = false
      if let text, !text.isEmpty { entry.text = text }
      // A tool card already shows its own failed state.
      if let error, entry.text.isEmpty, entry.kind == .reply { entry.text = error.localizedDescription }
    }
  }

  private func update(_ reply: (Key, UUID)?, _ change: (inout Entry) -> Void) {
    // Change in place. Copying a long animation file for every token would be slow.
    guard let (key, id) = reply, let index = logs[key]?.firstIndex(where: { $0.id == id }) else { return }
    change(&logs[key]![index])
  }

  private func append(_ entry: Entry, to key: Key) {
    logs[key, default: []].append(entry)
  }
}
