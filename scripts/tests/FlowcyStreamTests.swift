func verifyFlowcyStreamErrors() {
  let bare = ["type": "error"]
  precondition(FlowcyError.streamFailure(bare, hasPartialReply: false) == .stream)
  precondition(FlowcyError.streamFailure(bare, hasPartialReply: true) == .interrupted)
  precondition(FlowcyError.streamFailure(["type": "finish"], hasPartialReply: true) == nil)
  precondition(FlowcyError.streamFailure(["type": "finish", "finishReason": "stop"], hasPartialReply: true) == nil)

  let reason = "The model reached its output limit."
  let events: [[String: Any]] = [
    ["type": "error", "message": "  \(reason)\n"],
    ["type": "error", "error": reason],
    ["type": "error", "error": ["message": reason]],
    ["type": "error", "error": ["code": "max_output_tokens", "message": "Private draft"]],
    ["type": "finish", "finishReason": "length"],
    ["type": "finish", "finish_reason": "length"],
    ["type": "finish", "reason": "max_tokens"],
  ]
  for event in events {
    let error = FlowcyError.streamFailure(event, hasPartialReply: true)
    precondition(error == .provider(reason) && error?.localizedDescription.contains(reason) == true)
  }
  precondition(FlowcyError.providerMessage(["code": "model_not_allowed", "error": "Private draft"]) == "Choose an available Flowcy model.")
  for message in [" ", "Private draft", "Bearer example", "https://example.org/?token=test", "Details\nraw request",
                  "The model reached its output limit. Private draft", String(repeating: "a ", count: 300)] {
    let event = ["type": "error", "message": message, "text": "Private draft"]
    precondition(FlowcyError.streamFailure(event, hasPartialReply: false) == .stream)
    precondition(FlowcyError.streamFailure(event, hasPartialReply: true) == .interrupted)
    precondition(FlowcyError.providerMessage(["error": message]) == nil)
  }
  print("PASS: Flowcy stream diagnostics and incomplete replies")
}
