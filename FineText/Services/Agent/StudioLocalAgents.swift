import Foundation
import RxAgentSDK
import SwiftUI

/// Discovers and drives all installed coding agents (Codex, Claude Code, Google Antigravity,
/// and any enabled ACP agents managed by `FineTextAgents.manager`) for the dedicated Agent Chat window.
@MainActor @Observable final class StudioLocalAgents {
  struct Group: Identifiable, Sendable {
    let id: AgentClientID
    let name: String
    let models: [AgentModelOption]
    let fallbackLevels: [AgentReasoningOption]
  }

  struct Configuration: Equatable {
    let revision: Int
    let loaded: Bool
    let clients: [AgentClientReadiness]
  }

  var manager: AgentClientManager { FineTextAgents.manager }

  private static var discovery: Task<Void, Never>?
  private static func discover() async {
    if let discovery {
      await discovery.value
      return
    }
    let mgr = FineTextAgents.manager
    guard !mgr.hasLoaded else { return }
    let task = Task { await mgr.refresh(checkUpdates: false) }
    discovery = task
    await task.value
    discovery = nil
  }

  static let workingDirectory = URL.cachesDirectory.appending(
    path: "FineText/Agent",
    directoryHint: .isDirectory
  )

  private(set) var clientID: AgentClientID = .codex
  private(set) var model: String?
  private(set) var groups: [Group] = []
  var effort: String?
  var fast: Bool?
  private(set) var loading = false
  private var failure: String?
  private var loadedConfiguration: Configuration?
  private var probe = UUID()

  private var current: Group? { groups.first { $0.id == clientID } }
  private var selected: AgentModelOption? { current?.models.first { $0.id == model } }

  var levels: [AgentReasoningOption] {
    selected?.reasoningLevels ?? current?.fallbackLevels ?? []
  }

  var fastDefault: Bool? { selected?.fastModeDefault }

  var modelName: String { selected?.displayName ?? name }

  func effortTint(for effort: String?) -> Color {
    guard let index = levels.firstIndex(where: { $0.id == effort }) else { return .secondary }
    let progress = Double(index) / Double(max(1, levels.count - 1))
    return Color.blue
      .mix(with: .indigo, by: min(1, progress * 2))
      .mix(with: .purple, by: max(0, progress - 0.5))
  }

  var clients: [(id: AgentClientID, name: String)] {
    var list: [(id: AgentClientID, name: String)] = [
      (.codex, "Codex"),
      (.claudeCode, "Claude Code"),
    ]
    if manager.antigravity != nil {
      list.append((.antigravity, "Google Antigravity"))
    }
    for profile in manager.profiles where profile.enabled {
      let acpID = AgentClientID.acp(profile.installation.registryID ?? profile.id)
      list.append((acpID, profile.installation.name))
    }
    return list
  }

  var configuration: Configuration {
    Configuration(
      revision: manager.revision,
      loaded: manager.hasLoaded,
      clients: clients.map { manager.readiness(for: $0.id) }
    )
  }

  var name: String {
    current?.name ?? clients.first { $0.id == clientID }?.name ?? "Coding Agent"
  }

  var notice: String? {
    if (loading && current == nil) || !manager.hasLoaded {
      return "Checking coding agents…"
    }
    if let error = manager.lastStorageError { return error }
    if current == nil, let failure { return failure }
    switch manager.readiness(for: clientID).state {
    case .ready:
      return current == nil ? "Check your agent configuration in Coding Agents." : nil
    case .notInstalled:
      return "Install \(name) in Coding Agents."
    case .authRequired, .authExpired:
      return "Sign in to \(name) in Coding Agents."
    default:
      return "Check your \(name) configuration in Coding Agents."
    }
  }

  var ready: Bool { current != nil && notice == nil }

  func select(_ group: Group, model id: String?) { select(group.id, model: id) }

  /// Works before the agent's models have loaded. A model it doesn't offer is replaced then.
  func select(_ client: AgentClientID, model id: String?) {
    guard client != clientID || id != model else { return }
    clientID = client
    model = id
    effort = nil
    fast = nil
  }

  func restore(client: AgentClientID?, model: String?, effort: String?, fast: Bool?) {
    guard let client else { return }
    clientID = client
    self.model = model
    self.effort = effort
    self.fast = fast
  }

  func updateGroups(_ available: [Group]) {
    groups = available
    if current == nil, let firstReady = available.first {
      // Only fall back when the previously chosen client is not ready and we had no explicit ready client.
      if manager.readiness(for: clientID).state != .ready {
        clientID = firstReady.id
        model = firstReady.models.first?.id
        effort = nil
        fast = nil
      }
    }
    guard let group = current else { return }
    if selected == nil {
      select(group, model: group.models.first?.id)
    }
    if !levels.contains(where: { $0.id == effort }) { effort = nil }
    if fastDefault == nil { fast = nil }
  }

  /// Creates an `AgentClient` configured to reach FineText's in-process MCP `LocalToolServer`
  /// without granting filesystem or shell access.
  func makeClient(for id: AgentClientID) throws -> (any AgentClient)? {
    let status = manager.readiness(for: id)
    guard status.state == .ready, manager.lastStorageError == nil else { return nil }
    switch id {
    case .codex:
      return CodexClient(
        binaryPath: status.executablePath,
        accountDirectory: manager.activeAccountDirectory(for: .codex),
        sandbox: .readOnly,
        mcpVerification: .init(requiredBridgeName: LocalToolServer.serverName)
      )
    case .claudeCode:
      return ClaudeCodeClient(
        binaryPath: status.executablePath,
        accountDirectory: manager.activeAccountDirectory(for: .claude),
        preapprovedTools: []
      )
    default:
      return try manager.client(for: id)
    }
  }

  func prepare() async {
    await Self.discover()
    guard !Task.isCancelled else { return }
    let snapshot = configuration
    guard loadedConfiguration != snapshot else { return }
    let token = UUID()
    probe = token
    loading = true
    failure = nil
    groups = []
    loadedConfiguration = nil
    defer { if token == probe { loading = false } }

    do {
      try FileManager.default.createDirectory(at: Self.workingDirectory, withIntermediateDirectories: true)
      let available = clients.filter { manager.readiness(for: $0.id).state == .ready }
      let directory = Self.workingDirectory
      await withTaskGroup(of: Group.self) { tasks in
        var order = [AgentClientID]()
        for (id, name) in available where !order.contains(id) {
          do {
            guard let client = try makeClient(for: id) else { continue }
            order.append(id)
            tasks.addTask {
              let models = await client.availableModels(workingDirectory: directory)
              let needsLevels = models.isEmpty || models.contains { $0.reasoningLevels == nil }
              let levels = needsLevels ? await client.availableReasoningLevels() : []
              return Group(id: id, name: name, models: models, fallbackLevels: levels)
            }
          } catch {
            failure = error.localizedDescription
          }
        }
        var results = [AgentClientID: Group]()
        for await group in tasks {
          guard !Task.isCancelled, token == probe, snapshot == configuration else { return }
          results[group.id] = group
          updateGroups(order.compactMap { results[$0] })
        }
        if !Task.isCancelled, token == probe, failure == nil, snapshot == configuration {
          loadedConfiguration = snapshot
        }
      }
    } catch {
      failure = error.localizedDescription
    }
  }
}

/// Only allows FineText's own MCP tool server tools for this turn; denies all CLI built-in tools.
struct FineTextAgentPermissions: PermissionResolving {
  let threadID: AgentThreadID
  let allowedNames: Set<String>

  func resolve(_ request: PermissionRequest) async -> PermissionDecision {
    guard request.threadID == threadID,
          MCPToolName.server(of: request.toolName) == LocalToolServer.serverName,
          allowedNames.contains(MCPToolName.bare(request.toolName)) else {
      return await DenyAllPermissions().resolve(request)
    }
    return .allow
  }
}
