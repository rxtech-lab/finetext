import Foundation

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

/// Chat completions accept uploaded images only, so inline ones are uploaded once and referenced.
func verifyFlowcyChatImages() async throws {
  let configuration = URLSessionConfiguration.ephemeral
  configuration.protocolClasses = [EmailAPIProtocol.self]
  let session = URLSession(configuration: configuration)
  defer { session.invalidateAndCancel(); EmailAPIProtocol.handler = nil }

  let image = Data("jpeg".utf8), id = "fbb6800c-6b70-4d05-8756-3317d85fa8d9"
  nonisolated(unsafe) var stored = 0, status = 200, type = "image/jpeg"
  EmailAPIProtocol.handler = { request in
    precondition(request.url?.absoluteString == "https://storage.invalid/put?signature=1" && request.httpMethod == "PUT")
    precondition(request.value(forHTTPHeaderField: "Content-Type") == type)
    precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
    stored += 1
    return (status, [:], Data())
  }
  let requestUpload: @Sendable (Data) async throws -> Data = { body in
    let input = try JSONSerialization.jsonObject(with: body) as! [String: Any]
    precondition(input["content_type"] as? String == type && input["size_bytes"] as? Int ?? 0 > 0)
    precondition(input["filename"] as? String == (type == "image/png" ? "image.png" : "image.jpg"))
    return Data("""
    {"upload_url":"https://storage.invalid/put?signature=1","object_key":"ai-media/video-inputs/me/\(id)",
     "headers":{"content-type":"\(type)"},"expires_at":"2026-12-25T00:00:00.000Z"}
    """.utf8)
  }
  func body(_ url: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["model": "writer", "stream": false, "messages": [
      ["role": "system", "content": "Review"],
      ["role": "user", "content": [["type": "text", "text": "Frames"], ["type": "image_url", "image_url": ["url": url]]]],
    ]] as [String: Any])
  }

  let inline = try body("data:image/jpeg;base64,\(image.base64EncodedString())")
  let failing = FlowcyChatImages(session: session)
  status = 403
  do {
    _ = try await failing.staged(inline, requestUpload: requestUpload)
    preconditionFailure("A failed upload must not be referenced")
  } catch APIError.http(403, _) {}
  (stored, status) = (0, 200)

  let images = FlowcyChatImages(session: session)
  for _ in 0..<2 {
    let result = try await images.staged(inline, requestUpload: requestUpload)
    let sent = try JSONSerialization.jsonObject(with: result) as! NSDictionary
    let expected = try JSONSerialization.jsonObject(with: body("flowcy-upload:\(id)")) as! NSDictionary
    precondition(sent == expected)
  }
  precondition(stored == 1, "The next round reuses the upload")

  let text = Data(#"{"messages":[{"role":"user","content":"Hello"}]}"#.utf8)
  let unchanged = try await images.staged(text, requestUpload: requestUpload)
  precondition(unchanged == text)
  do {
    _ = try await images.staged(body("data:image/gif;base64,AAAA"), requestUpload: requestUpload)
    preconditionFailure("A broken image must not be uploaded")
  } catch APIError.http(400, _) {}
  precondition(stored == 1)
  type = "image/png"
  let gif = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
  let converted = try await images.staged(body(gif), requestUpload: requestUpload)
  precondition(stored == 2 && String(decoding: converted, as: UTF8.self).contains("flowcy-upload:\(id)"), "GIF images are sent as PNG")

  precondition(FlowcyError.requestMessage(["error": ["message": "Invalid tool name", "type": "invalid_request_error"]]) == "Invalid tool name")
  precondition(FlowcyError.requestMessage(["error": "Invalid media input upload"]) == "Invalid media input upload")
  precondition(FlowcyError.requestMessage([:]) == nil)
  print("PASS: Flowcy chat image uploads, reuse and request errors")
}
