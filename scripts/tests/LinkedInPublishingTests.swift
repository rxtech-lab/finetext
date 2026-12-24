import Foundation

/// No keychain access or live posts. Verify every API call, including the uploaded bytes.
private actor LinkedInFixture {
  enum Mode { case success, singlePart, failedImage, noETag, invalidRange, processingFailure, denied, missingReceipt }
  let mode: Mode
  var requests: [URLRequest] = []
  var imageCount = 0
  var statusChecks = 0

  init(_ mode: Mode) { self.mode = mode }

  func send(_ request: URLRequest) throws -> (Data, URLResponse) {
    requests.append(request)
    let url = request.url!
    let owner = "urn:li:person:test"
    func response(_ json: [String: Any] = [:], _ code: Int = 200, _ headers: [String: String] = [:]) throws -> (Data, URLResponse) {
      let http = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)!
      return (try JSONSerialization.data(withJSONObject: json), http)
    }
    if url.host == "www.linkedin.com" {
      precondition(request.httpMethod == "PUT")
      if url.path.contains("image") {
        return try response([:], mode == .failedImage && imageCount == 2 ? 500 : 201)
      }
      precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
      let number = url.lastPathComponent
      let bytes = mode == .singlePart ? Data([0, 1, 2, 3, 4]) : (number == "1" ? Data([0, 1, 2]) : Data([3, 4]))
      precondition(request.httpBody == bytes)
      return try response([:], 200, mode == .noETag ? [:] : ["etag": "\"part-\(number)\""])
    }

    precondition(url.host == "api.linkedin.com")
    precondition(request.value(forHTTPHeaderField: "LinkedIn-Version") == LinkedInPublishingConnector.apiVersion)
    precondition(request.value(forHTTPHeaderField: "X-Restli-Protocol-Version") == "2.0.0")
    precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
    if mode == .denied { return try response([:], 401) }
    if request.httpMethod == "GET" {
      precondition(url.path == "/rest/videos/urn:li:video:test")
      statusChecks += 1
      let status = mode == .processingFailure ? "PROCESSING_FAILED" : (statusChecks == 1 ? "PROCESSING" : "AVAILABLE")
      return try response(["status": status])
    }
    precondition(request.httpMethod == "POST")
    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    if url.query == "action=initializeUpload" {
      let fields = body["initializeUploadRequest"] as! [String: Any]
      precondition(fields["owner"] as? String == owner)
      if url.path == "/rest/images" {
        imageCount += 1
        return try response(["value": ["image": "urn:li:image:\(imageCount)", "uploadUrl": "https://www.linkedin.com/image/\(imageCount)"]])
      }
      precondition(url.path == "/rest/videos" && fields["fileSizeBytes"] as? Int == 5)
      let parts: [[String: Any]] = mode == .singlePart ? [
        ["firstByte": 0, "lastByte": 4194303, "uploadUrl": "https://www.linkedin.com/video/1"],
      ] : [
        ["firstByte": 0, "lastByte": 2, "uploadUrl": "https://www.linkedin.com/video/1"],
        ["firstByte": mode == .invalidRange ? 4 : 3, "lastByte": 5, "uploadUrl": "https://www.linkedin.com/video/2"],
      ]
      return try response(["value": ["video": "urn:li:video:test", "uploadToken": "ticket", "uploadInstructions": parts] as [String: Any]])
    }
    if url.query == "action=finalizeUpload" {
      precondition(url.path == "/rest/videos")
      let finalize = body["finalizeUploadRequest"] as! [String: Any]
      precondition(finalize["video"] as? String == "urn:li:video:test")
      precondition(finalize["uploadToken"] as? String == "ticket")
      precondition(finalize["uploadedPartIds"] as? [String] == (mode == .singlePart ? ["part-1"] : ["part-1", "part-2"]))
      return try response()
    }
    precondition(url.path == "/rest/posts" && body["author"] as? String == owner)
    return try response([:], 201, mode == .missingReceipt ? [:] : ["x-restli-id": "urn:li:share:123"])
  }
}

enum LinkedInPublishingTests {
  @MainActor static func run(in directory: URL) async throws {
    let account = PublishingAccountSnapshot(PublishingAccount(
      platform: .linkedin, handle: "test", displayName: "Test", remoteAccountID: "urn:li:person:test"
    ))
    let post = PlatformComposition(draftID: UUID(), platform: .linkedin, caption: "Test caption")
    func asset(_ name: String, _ kind: MediaAssetKind, _ data: Data? = nil) throws -> MediaAssetSnapshot {
      let model = MediaAsset(kind: kind, title: name, relativeFilePath: name,
                             mimeType: kind == .image ? "image/png" : "video/mp4", source: .imported)
      let snapshot = MediaAssetSnapshot(model, directory: directory)
      try data?.write(to: snapshot.localFileURL)
      return snapshot
    }
    let one = try asset("first.png", .image, Data([1]))
    let two = try asset("second.png", .image, Data([2]))
    let video = try asset("movie.mp4", .video, Data([0, 1, 2, 3, 4]))
    let render = try asset("render.mp4", .renderedVideo, Data([0, 1, 2, 3, 4]))
    let missing = try asset("missing.png", .image)
    let audio = try asset("song.mp3", .audio)
    func publish(_ assets: [MediaAssetSnapshot], mode: LinkedInFixture.Mode = .success,
                 expected: PublicationState = .published, selected: [UUID]? = nil) async throws -> [URLRequest] {
      post.mediaAssetIDs = selected ?? assets.map(\.id)
      let fixture = LinkedInFixture(mode)
      let publisher = LinkedInPublishingConnector(send: { try await fixture.send($0) }, accessToken: { _ in "test" })
      let result = try await publisher.publish(composition: PlatformCompositionSnapshot(post), mediaAssets: assets,
                                               account: account, idempotencyKey: "fixture")
      precondition(result.state == expected, result.errorMessage ?? "Wrong LinkedIn outcome")
      let requests = await fixture.requests
      let posts = requests.filter { $0.url?.path == "/rest/posts" }
      precondition(posts.count == (expected == .published || expected == .needsVerification ? 1 : 0))
      if expected == .published { precondition(result.remotePostID == "urn:li:share:123") }
      else { precondition(result.remotePostID == nil) }
      return requests
    }
    func body(_ requests: [URLRequest]) throws -> [String: Any] {
      try JSONSerialization.jsonObject(with: requests.last!.httpBody!) as! [String: Any]
    }

    let text = try body(await publish([]))
    precondition(text["commentary"] as? String == post.caption && text["content"] == nil)
    let single = try body(await publish([one]))
    let content = single["content"] as! [String: [String: String]]
    precondition(content["media"]?["id"] == "urn:li:image:1")
    let multi = try await publish([two, one], selected: [one.id, two.id])
    precondition(multi.filter { $0.httpMethod == "PUT" }.compactMap(\.httpBody) == [Data([1]), Data([2])])
    let group = try body(multi)["content"] as! [String: [String: [[String: String]]]]
    precondition(group["multiImage"]?["images"]?.map { $0["id"]! } == ["urn:li:image:1", "urn:li:image:2"])

    for movie in [video, render] {
      let singlePart = movie.kind == .renderedVideo
      let requests = try await publish([movie], mode: singlePart ? .singlePart : .success)
      let media = try body(requests)["content"] as! [String: [String: String]]
      precondition(media["media"]?["id"] == "urn:li:video:test")
      let methods = ["POST"] + Array(repeating: "PUT", count: singlePart ? 1 : 2) + ["POST", "GET", "GET", "POST"]
      precondition(requests.compactMap(\.httpMethod) == methods)
    }
    _ = try await publish([one, two], mode: .failedImage, expected: .rejected)
    for failure in [LinkedInFixture.Mode.noETag, .invalidRange, .processingFailure] {
      _ = try await publish([video], mode: failure, expected: .rejected)
    }
    _ = try await publish([one], mode: .denied, expected: .authorizationExpired)
    _ = try await publish([one], mode: .missingReceipt, expected: .needsVerification)
    let lost = try await publish([], expected: .rejected, selected: [one.id])
    precondition(lost.isEmpty)
    let many = try (0..<21).map { try asset("photo-\($0).png", .image, Data([1])) }
    for invalid in [[one, video], [render, video], [audio], [missing], many] {
      let requests = try await publish(invalid, expected: .rejected)
      precondition(requests.isEmpty)
    }
    post.caption = ""
    _ = try await publish([one])
    _ = try await publish([], expected: .rejected)
    print("PASS: LinkedIn text, ordered images, multipart video, processing, media validation and failure handling")
  }
}
