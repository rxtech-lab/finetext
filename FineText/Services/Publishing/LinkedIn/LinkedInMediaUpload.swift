import Foundation

/// LinkedIn supplies the upload destinations. Media goes straight from the device
/// to LinkedIn, never through the OAuth broker.
struct LinkedInMediaUpload {
  typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  let owner: String
  let token: String
  let send: Send

  struct Failure: LocalizedError {
    let message: String
    var authorizationExpired = false
    var errorDescription: String? { message }
  }

  private struct Result<Value: Decodable>: Decodable {
    let value: Value
  }

  private struct Image: Decodable {
    let image: String
    let uploadUrl: URL
  }

  private struct Video: Decodable {
    struct Part: Decodable {
      let uploadUrl: URL
      let firstByte: Int
      let lastByte: Int
    }

    let video: String
    let uploadToken: String?
    let uploadInstructions: [Part]
  }

  private struct VideoStatus: Decodable {
    let status: String
  }

  static func validate(_ assets: [MediaAssetSnapshot], selected: [UUID]) -> String? {
    guard selected.count == assets.count, Set(selected) == Set(assets.map(\.id)) else {
      return "A LinkedIn attachment is missing. Reselect your media before publishing."
    }
    guard assets.count <= 20, assets.allSatisfy({ $0.kind == .image }) ||
            (assets.count == 1 && assets[0].kind.isVideoCompatible) else {
      return "Choose up to 20 images or one video for LinkedIn."
    }
    for asset in assets {
      let url = asset.localFileURL
      guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true, (values.fileSize ?? 0) > 0,
            FileManager.default.isReadableFile(atPath: url.path) else {
        return "“\(asset.title)” is missing, empty or unreadable. Reselect the file."
      }
      let ext = url.pathExtension.lowercased()
      if asset.kind == .image {
        guard ["jpg", "jpeg", "png", "gif"].contains(ext) else {
          return "Choose a JPEG, PNG or GIF image for LinkedIn."
        }
      } else if ext != "mp4" {
        return "Export “\(asset.title)” as an MP4 video for LinkedIn."
      }
    }
    return nil
  }

  func request(_ endpoint: String, json: [String: Any]? = nil) throws -> URLRequest {
    guard let url = URL(string: "https://api.linkedin.com/rest/" + endpoint) else {
      throw Failure(message: "Invalid LinkedIn endpoint.")
    }
    var request = URLRequest(url: url)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue(LinkedInPublishingConnector.apiVersion, forHTTPHeaderField: "LinkedIn-Version")
    request.setValue("2.0.0", forHTTPHeaderField: "X-Restli-Protocol-Version")
    if let json {
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: json)
    }
    return request
  }

  private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    let (data, response) = try await send(request)
    guard let http = response as? HTTPURLResponse else {
      throw Failure(message: "LinkedIn returned an invalid upload response.")
    }
    if http.statusCode == 401 || (http.statusCode == 403 && request.url?.host == "api.linkedin.com") {
      throw Failure(message: "Reconnect LinkedIn with direct publishing enabled.", authorizationExpired: true)
    }
    guard (200...299).contains(http.statusCode) else {
      throw Failure(message: "LinkedIn media upload failed (HTTP \(http.statusCode)). No post was created.")
    }
    return (data, http)
  }

  private func initialize<Value: Decodable>(_ endpoint: String, fields: [String: Any]) async throws -> Value {
    let req = try request(endpoint + "?action=initializeUpload", json: ["initializeUploadRequest": fields])
    let (data, _) = try await perform(req)
    return try JSONDecoder().decode(Result<Value>.self, from: data).value
  }

  private func put(_ data: Data, to url: URL, image: Bool = false) async throws -> HTTPURLResponse {
    guard url.scheme == "https", let host = url.host?.lowercased(),
          host == "linkedin.com" || host.hasSuffix(".linkedin.com") || host.hasSuffix(".licdn.com") else {
      throw Failure(message: "LinkedIn returned an invalid media upload destination.")
    }
    var req = URLRequest(url: url)
    req.httpMethod = "PUT"
    req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    if image && host == "www.linkedin.com" {
      req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    req.httpBody = data
    return try await perform(req).1
  }

  func content(for assets: [MediaAssetSnapshot]) async throws -> [String: Any] {
    if let video = assets.first, video.kind.isVideoCompatible {
      let urn = try await uploadVideo(video.localFileURL)
      return ["media": ["id": urn]]
    }

    var images: [[String: String]] = []
    for asset in assets {
      let image: Image = try await initialize("images", fields: ["owner": owner])
      guard image.image.hasPrefix("urn:li:image:") else {
        throw Failure(message: "LinkedIn did not return an image ID.")
      }
      let bytes = try Data(contentsOf: asset.localFileURL, options: .mappedIfSafe)
      guard !bytes.isEmpty else { throw Failure(message: "The selected image is empty.") }
      _ = try await put(bytes, to: image.uploadUrl, image: true)
      images.append(["id": image.image])
    }
    // w_member_social is write-only for images. A status GET would fail even after a successful PUT.
    if images.count == 1 { return ["media": images[0]] }
    return ["multiImage": ["images": images]]
  }

  private func uploadVideo(_ url: URL) async throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    guard let size = Int(exactly: try file.seekToEnd()), size > 0 else {
      throw Failure(message: "The selected video has an invalid size.")
    }
    try file.seek(toOffset: 0)
    let upload: Video = try await initialize("videos", fields: [
      "owner": owner, "fileSizeBytes": size, "uploadCaptions": false, "uploadThumbnail": false,
    ])
    let invalid = Failure(message: "LinkedIn returned incomplete video upload instructions.")
    guard upload.video.hasPrefix("urn:li:video:"), !upload.uploadInstructions.isEmpty else { throw invalid }

    // LinkedIn's byte ranges are inclusive. Read only the current part, even for large movies.
    var offset = 0
    var ids: [String] = []
    for part in upload.uploadInstructions {
      guard part.firstByte == offset, offset < size, part.lastByte >= offset,
            part.lastByte - offset < 4 * 1024 * 1024 else { throw invalid }
      // The final instruction can describe a full 4 MiB slot even for a shorter file.
      let count = min(size - offset, part.lastByte - offset + 1)
      guard let bytes = try file.read(upToCount: count), bytes.count == count else {
        throw Failure(message: "The video changed during upload. Reselect the file.")
      }
      let response = try await put(bytes, to: part.uploadUrl)
      guard let etag = response.value(forHTTPHeaderField: "ETag")?.trimmed
        .trimmingCharacters(in: CharacterSet(charactersIn: "\"")), !etag.isEmpty else {
        throw Failure(message: "LinkedIn did not confirm a video part. No post was created.")
      }
      ids.append(etag)
      offset += count
    }
    guard offset == size else { throw invalid }
    let finalize = try request("videos?action=finalizeUpload", json: [
      "finalizeUploadRequest": [
        "video": upload.video, "uploadToken": upload.uploadToken ?? "", "uploadedPartIds": ids,
      ] as [String: Any],
    ])
    _ = try await perform(finalize)
    try await waitForVideo(upload.video)
    return upload.video
  }

  private func waitForVideo(_ urn: String) async throws {
    let encoded = urn.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? urn
    var req = try request("videos/" + encoded)
    req.cachePolicy = .reloadIgnoringLocalCacheData
    for attempt in 0..<60 {
      if attempt > 0 { try await Task.sleep(for: .seconds(min(5, attempt))) }
      let (data, _) = try await perform(req)
      switch try JSONDecoder().decode(VideoStatus.self, from: data).status {
      case "AVAILABLE": return
      case "WAITING_UPLOAD", "PROCESSING": continue
      default: throw Failure(message: "LinkedIn could not process the video. Check the MP4 and try again.")
      }
    }
    throw Failure(message: "LinkedIn is still processing the video. No post was created. Try again later.")
  }
}
