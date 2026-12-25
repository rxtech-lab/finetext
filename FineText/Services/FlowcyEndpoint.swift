import CryptoKit
import Foundation
import ImageIO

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

  /// Why Flowcy refused a request before running a model. Chat completions nest the message as OpenAI does,
  /// other endpoints return it as text. Neither contains a provider's own message.
  static func requestMessage(_ event: [String: Any]) -> String? {
    providerMessage(event) ?? event["error"] as? String ?? (event["error"] as? [String: Any])?["message"] as? String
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

/// Flowcy's chat completions reject inline images. They have to be uploaded to its storage first,
/// then referenced as `flowcy-upload:<id>`.
actor FlowcyChatImages {
  private static let types = ["image/png": "png", "image/jpeg": "jpg", "image/webp": "webp", "image/heic": "heic"]
  private static let maximumBytes = 6_000_000
  /// Flowcy deletes uploads after a few days.
  private static let lifetime: TimeInterval = 86_400

  private let session: URLSession
  /// Each round of a tool-calling turn sends the same images again.
  private var uploaded: [SHA256.Digest: (reference: String, date: Date)] = [:]

  init(session: URLSession = .shared) { self.session = session }

  /// Replace the inline images in a chat completions body. `requestUpload` posts to `uploads` and returns its reply.
  func staged(_ body: Data, requestUpload: @Sendable (Data) async throws -> Data) async throws -> Data {
    guard body.range(of: Data("\"data:image".utf8)) != nil,
          var request = try JSONSerialization.jsonObject(with: body) as? [String: Any],
          var messages = request["messages"] as? [[String: Any]] else { return body }
    for index in messages.indices {
      guard var parts = messages[index]["content"] as? [[String: Any]] else { continue }
      for part in parts.indices {
        guard var image = parts[part]["image_url"] as? [String: Any],
              let url = image["url"] as? String, url.hasPrefix("data:") else { continue }
        image["url"] = try await reference(for: url, requestUpload: requestUpload)
        parts[part]["image_url"] = image
      }
      messages[index]["content"] = parts
    }
    request["messages"] = messages
    return try JSONSerialization.data(withJSONObject: request)
  }

  private func reference(for url: String, requestUpload: @Sendable (Data) async throws -> Data) async throws -> String {
    let pieces = url.dropFirst("data:".count).split(separator: ";base64,", maxSplits: 1)
    guard pieces.count == 2, var data = Data(base64Encoded: String(pieces[1])), !data.isEmpty else { throw Self.unreadable }
    var type = pieces[0].lowercased()
    if Self.types[type] == nil { (data, type) = (try Self.png(data), "image/png") }
    guard data.count <= Self.maximumBytes else { throw APIError.http(413, "Flowcy accepts images up to 6 MB.") }
    let digest = SHA256.hash(data: data)
    if let saved = uploaded[digest], saved.date.timeIntervalSinceNow > -Self.lifetime { return saved.reference }

    struct Upload: Decodable { let upload_url: URL; let object_key: String; let headers: [String: String] }
    let reply = try await requestUpload(JSONSerialization.data(withJSONObject: [
      "filename": "image.\(Self.types[type]!)", "content_type": type, "size_bytes": data.count,
    ]))
    let upload = try JSONDecoder().decode(Upload.self, from: reply)
    guard let id = upload.object_key.split(separator: "/").last.flatMap({ UUID(uuidString: String($0)) }) else {
      throw FlowcyError.stream
    }
    // The URL is already signed. The account's token must not go to the storage host.
    var request = URLRequest(url: upload.upload_url, timeoutInterval: 120)
    request.httpMethod = "PUT"
    for (name, value) in upload.headers { request.setValue(value, forHTTPHeaderField: name) }
    let (_, response) = try await session.upload(for: request, from: data)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw APIError.http(status, "The image could not be uploaded to Flowcy.") }

    let reference = "flowcy-upload:\(id.uuidString.lowercased())"
    uploaded[digest] = (reference, .now)
    return reference
  }

  private static let unreadable = APIError.http(400, "This image can’t be read. Attach a PNG or JPEG image.")

  /// Flowcy doesn't store every format the chat accepts, such as GIF. Send the first frame of those.
  private static func png(_ data: Data) throws -> Data {
    let output = NSMutableData()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else { throw unreadable }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw unreadable }
    return output as Data
  }
}
