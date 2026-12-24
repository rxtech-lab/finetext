import Foundation

enum FlowcyEndpoint {
  static let baseURL = URL(string: "https://flowcy.dev")!
  #if DEBUG
  static let searchBaseURL = URL(string: "http://localhost:3000")!
  #else
  static let searchBaseURL = baseURL
  #endif
  static let mediaBaseURL = searchBaseURL
}

enum FlowcyError: LocalizedError, Equatable {
  case signedOut, sessionExpired, limitReached, stream, interrupted
  case provider(String)

  /// Workflow errors persist. Map known reasons to fixed text, since a provider's
  /// message can quote a draft or credentials even in a short, single-line error.
  static func providerMessage(_ event: [String: Any]) -> String? {
    let nested = event["error"] as? [String: Any]
    let reasons = [event["code"], nested?["code"], event["reason"], event["finishReason"], event["finish_reason"],
                   event["message"], nested?["message"], event["error"]]
    for case let reason as String in reasons {
      switch reason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
      case "length", "max_tokens", "max_output_tokens", "the model reached its output limit.":
        return outputLimit
      case "request too large":
        return "The request is too large. Shorten the input."
      case "context_length_exceeded":
        return "The request is too large. Shorten the input or choose a model with a larger context window."
      case "model_not_allowed", "agent model is not available", "select a configured agent model":
        return "Choose an available Flowcy model."
      case "rate_limited", "allowance_insufficient", "chat rate limit reached":
        return LocalizableKey.flowcyLimitReached.string
      case "metering_unavailable", "admission_unavailable", "agent model catalog is unavailable":
        return "Flowcy is temporarily unavailable. Try again later."
      default: continue
      }
    }
    return nil
  }

  /// Flowcy reports a reply that reached its output limit as a bare error, with or without partial text.
  var mayBeOutputLimit: Bool {
    self == .interrupted || self == .stream || self == .provider(Self.outputLimit)
  }
  private static let outputLimit = "The model reached its output limit."

  /// Native chat normally ends with a bare finish or error. A partial reply before
  /// an error indicates interruption, but doesn't establish the cause.
  static func streamFailure(_ event: [String: Any], hasPartialReply: Bool) -> FlowcyError? {
    if event["type"] as? String == "finish" {
      guard let reason = event["finishReason"] as? String ?? event["finish_reason"] as? String ?? event["reason"] as? String,
            !["stop", "tool-calls", "tool_calls"].contains(reason) else { return nil }
    }
    if let message = providerMessage(event) { return .provider(message) }
    return hasPartialReply ? .interrupted : .stream
  }

  var errorDescription: String? {
    switch self {
    case .signedOut: LocalizableKey.flowcySignInRequired.string
    case .sessionExpired: LocalizableKey.flowcySessionExpired.string
    case .limitReached: LocalizableKey.flowcyLimitReached.string
    case .stream: LocalizableKey.flowcyStreamFailed.string
    case .interrupted: LocalizableKey.flowcyInterrupted.string
    case .provider(let message): "\(LocalizableKey.flowcyStreamFailed.string) \(message)"
    }
  }
}
