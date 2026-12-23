import Foundation
import RxAgentSDK

/// Stable legacy IDs continue to mean the CLI's configured default.
enum CLIModels {
  static func explicitModel(_ id: String) -> String? {
    ["codex-text", "claude-code-text", "codex-image", "agent-default"].contains(id) ? nil : id
  }
}

enum AgentTextSession {
  static func codex(_ install: CodexInstall) -> CodexClient {
    codex(executable: install.executable, accountDirectory: nil)
  }

  static func codex(executable: URL, accountDirectory: URL?) -> CodexClient {
    CodexClient(binaryPath: executable.path, accountDirectory: accountDirectory, approvalPolicy: .untrusted, sandbox: .readOnly,
                environment: CodexLocator.environment(for: executable))
  }

  static func claude(_ install: ClaudeCodeInstall) -> ClaudeCodeClient {
    claude(executable: install.executable, accountDirectory: nil)
  }

  static func claude(executable: URL, accountDirectory: URL?) -> ClaudeCodeClient {
    ClaudeCodeClient(binaryPath: executable.path, accountDirectory: accountDirectory,
                     extraArguments: ["--no-session-persistence", "--tools", "", "--disable-slash-commands",
                                      "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}"],
                     environment: ClaudeCodeLocator.environment(for: executable), preapprovedTools: [])
  }

  /// A new SDK client and thread per writing request prevent drafts sharing context.
  static func chat(
    client: any AgentClient, messages: [ChatMessage], model: String?, status: String,
    onStatus: @MainActor @Sendable @escaping (String) -> Void,
    onUsage: @MainActor @Sendable @escaping (GenerationUsage) -> Void = { _ in },
    onThinking: @MainActor @Sendable @escaping (String) -> Void = { _ in },
    onDelta: @MainActor @Sendable @escaping (String) -> Void
  ) async throws -> String {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FineText-Agent-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let prompt = messages.map(\.content).joined(separator: "\n\n")
    let request = AgentSendRequest(threadID: AgentThreadID(), prompt: prompt, workingDirectory: directory,
                                   model: model, allowedTools: [])
    return try await withTaskCancellationHandler {
      defer { Task {
        await client.cancel(turn: request.turnID)
        await client.endSession(thread: request.threadID)
      } }
      try Task.checkCancellation()
      await onStatus(status)
      var reply = ""
      for await event in client.send(request) {
        try Task.checkCancellation()
        switch event {
        case .usage(let usage), .messageEnded(_, let usage?):
          await onUsage(GenerationUsage(inputTokens: usage.inputTokens, outputTokens: usage.outputTokens,
                                       cachedTokens: usage.cacheReadTokens, costUSD: usage.totalCostUSD))
        case .textDelta(let delta):
          reply += delta
          await onDelta(delta)
        case .thinkingDelta(let delta):
          await onThinking(delta)
        case .permissionRequested:
          throw APIError.http(0, "This analysis cannot grant tool permissions.")
        case .failed(let error):
          if error == .cancelled { throw CancellationError() }
          throw APIError.http(0, error.description)
        case .turnEnded(let result):
          if result.isBackgroundFollowUp { continue }
          if let usage = result.usage {
            await onUsage(GenerationUsage(inputTokens: usage.inputTokens, outputTokens: usage.outputTokens,
                                         cachedTokens: usage.cacheReadTokens, costUSD: usage.totalCostUSD))
          }
          guard !result.isError else { throw APIError.http(0, LocalizableKey.requestFailed.string) }
          guard !reply.trimmed.isEmpty else { throw APIError.empty }
          return reply
        default: break
        }
      }
      try Task.checkCancellation()
      throw APIError.empty
    } onCancel: {
      Task { await client.cancel(turn: request.turnID) }
    }
  }
}

@MainActor enum FineTextAgents {
  static let manager = AgentClientManager()

  /// A client that can reach FineText's tool server, without file or shell access.
  static func toolClient(_ id: AgentClientID, executable: URL? = nil) throws -> (any AgentClient)? {
    let path = manager.readiness(for: id).executablePath ?? executable?.path
    switch id {
    case .codex:
      return CodexClient(binaryPath: path, accountDirectory: manager.activeAccountDirectory(for: .codex), sandbox: .readOnly,
                         environment: path.map { CodexLocator.environment(for: URL(fileURLWithPath: $0)) } ?? [:],
                         mcpVerification: .init(requiredBridgeName: LocalToolServer.serverName))
    case .claudeCode:
      return ClaudeCodeClient(binaryPath: path, accountDirectory: manager.activeAccountDirectory(for: .claude),
                              environment: path.map { ClaudeCodeLocator.environment(for: URL(fileURLWithPath: $0)) } ?? [:],
                              preapprovedTools: [])
    default:
      return try manager.client(for: id)
    }
  }

  static func client(_ id: AgentClientID) throws -> any AgentClient {
    let path = manager.readiness(for: id).executablePath
    if id == .codex, let path {
      return AgentTextSession.codex(executable: URL(fileURLWithPath: path),
                                    accountDirectory: manager.activeAccountDirectory(for: .codex))
    }
    if id == .claudeCode, let path {
      return AgentTextSession.claude(executable: URL(fileURLWithPath: path),
                                     accountDirectory: manager.activeAccountDirectory(for: .claude))
    }
    guard let client = try manager.client(for: id) else {
      throw APIError.http(0, "Check the selected client in Settings → Coding Agents.")
    }
    return client
  }
}
