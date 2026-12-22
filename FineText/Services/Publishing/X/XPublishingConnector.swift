import Foundation

/// X (Twitter) API v2 connector: text, images, video; metered impressions & engagement metrics.
struct XPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .x

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .x,
      supportedMediaKinds: [.image, .video, .renderedVideo],
      requiresCompanionBackend: false,
      requiresHostedMedia: false,
      isMetered: true,
      availabilityNote: "Share in your browser without connecting X. Direct publishing and analytics use the metered X API.",
      oauthAuthorizeURL: "https://x.com/i/oauth2/authorize",
      officialDocsURL: "https://docs.x.com/x-api/posts/manage-tweets/introduction",
      nativeMetrics: MetricKey.nativeKeys(for: .x)
    )
  }

  func validate(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot?
  ) -> [CompositionValidationIssue] {
    var issues: [CompositionValidationIssue] = []
    if let account, !account.publishingPermission.canDirectPublish {
      issues.append(.init(severity: .blocker, code: "auth", message: "X account '\(account.handle)' is not authorized for direct publishing (\(account.publishingPermission.displayName)).", suggestedAction: "Reconnect X"))
    }
    if Self.composedText(for: composition).isEmpty && (account == nil || mediaAssets.isEmpty) {
      let message = account == nil ? "Add a caption to share in your browser." : "X post needs text or media."
      issues.append(.init(severity: .blocker, code: "empty", message: message, suggestedAction: "Add Caption"))
    }
    if let limit = composition.captionLimit, composition.caption.count > limit {
      issues.append(.init(severity: account == nil ? .warning : .blocker, code: "length", message: "X caption exceeds \(limit) characters (\(composition.caption.count)/\(limit)).", suggestedAction: "Shorten with X Preset"))
    }
    if composition.unresolvedClaimCount > 0 {
      issues.append(.init(severity: .warning, code: "claims", message: "\(composition.unresolvedClaimCount) unverified factual claim(s) carried from fact check.", suggestedAction: "Review Claims"))
    }
    return issues
  }

  func publish(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot,
    idempotencyKey: String
  ) async throws -> PublishOutcome {
    guard account.publishingPermission.canDirectPublish else {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "X publishing authorization expired.")
    }

    if account.isSimulated {
      let postID = "x_\(idempotencyKey.prefix(10))"
      let handle = account.handle.replacingOccurrences(of: "@", with: "")
      return PublishOutcome(
        state: .published,
        remotePostID: postID,
        remotePostURL: "https://x.com/\(handle)/status/\(postID)",
        errorMessage: nil
      )
    }

    let token: String
    do {
      token = try await SocialOAuthService.validAccessToken(for: account)
    } catch {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: error.localizedDescription)
    }

    // Upload attached images (up to 4) via X API v2 media upload when available on disk.
    var mediaIDs: [String] = []
    for asset in mediaAssets.filter({ $0.kind == .image }).prefix(4) {
      let fileURL = asset.localFileURL
      guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
      if let uploadedID = try? await uploadImageMedia(fileURL: fileURL, mimeType: asset.mimeType, token: token) {
        mediaIDs.append(uploadedID)
      }
    }

    var body: [String: Any] = ["text": Self.composedText(for: composition)]
    if !mediaIDs.isEmpty {
      body["media"] = ["media_ids": mediaIDs]
    }

    var req = URLRequest(url: URL(string: "https://api.x.com/2/tweets")!)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: body)

    let (data, response) = try await URLSession.shared.data(for: req)
    guard let http = response as? HTTPURLResponse else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Invalid HTTP response from X API.")
    }
    if http.statusCode == 401 || http.statusCode == 403 {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: extractXError(data) ?? "X authorization expired or lacks tweet.write scope.")
    }
    guard (200...299).contains(http.statusCode) else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: extractXError(data) ?? "X API rejected the post (HTTP \(http.statusCode)).")
    }

    struct TweetCreateResponse: Decodable {
      struct DataObj: Decodable { let id: String }
      let data: DataObj
    }
    let created = try JSONDecoder().decode(TweetCreateResponse.self, from: data)
    let handle = account.handle.replacingOccurrences(of: "@", with: "")
    return PublishOutcome(
      state: .published,
      remotePostID: created.data.id,
      remotePostURL: "https://x.com/\(handle)/status/\(created.data.id)",
      errorMessage: nil
    )
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    guard let remotePostID else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Unable to confirm remote status without an X post ID.")
    }
    let handle = account.handle.replacingOccurrences(of: "@", with: "")
    if account.isSimulated {
      return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://x.com/\(handle)/status/\(remotePostID)", errorMessage: nil)
    }

    let token = try await SocialOAuthService.validAccessToken(for: account)
    var req = URLRequest(url: URL(string: "https://api.x.com/2/tweets/\(remotePostID)")!)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await URLSession.shared.data(for: req)
    guard let http = response as? HTTPURLResponse else {
      return PublishOutcome(state: .needsVerification, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "Unable to verify X post status.")
    }
    if http.statusCode == 401 {
      return PublishOutcome(state: .authorizationExpired, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "X authorization expired.")
    }
    if (200...299).contains(http.statusCode) {
      return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://x.com/\(handle)/status/\(remotePostID)", errorMessage: nil)
    }
    return PublishOutcome(state: .needsVerification, remotePostID: remotePostID, remotePostURL: nil, errorMessage: extractXError(data) ?? "Could not confirm X post (HTTP \(http.statusCode)).")
  }

  func fetchAnalytics(remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    guard account.analyticsPermission.canCollectAnalytics else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: "X analytics access unavailable.")
    }

    if account.isSimulated {
      let scale = max(1, Int(hoursSincePublish * 45))
      return AnalyticsFetchOutcome(
        metrics: [
          .impressions: scale * 8,
          .likes: max(1, scale / 2),
          .replies: max(0, scale / 14),
          .reposts: max(0, scale / 18),
          .quotes: 0,
          .saves: nil,
        ],
        periodKind: .cumulative,
        remoteStatus: .live,
        analyticsState: .active,
        isProcessing: false,
        errorMessage: nil
      )
    }

    let token: String
    do {
      token = try await SocialOAuthService.validAccessToken(for: account)
    } catch {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: error.localizedDescription)
    }

    let fields = "public_metrics,non_public_metrics,organic_metrics"
    var req = URLRequest(url: URL(string: "https://api.x.com/2/tweets/\(remotePostID)?tweet.fields=\(fields)")!)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

    let (data, response) = try await URLSession.shared.data(for: req)
    guard let http = response as? HTTPURLResponse else {
      throw URLError(.badServerResponse)
    }
    if http.statusCode == 401 || http.statusCode == 403 {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: extractXError(data) ?? "X analytics authorization expired.")
    }
    if http.statusCode == 404 {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .deletedRemotely, analyticsState: .unavailable, isProcessing: false, errorMessage: "Post not found on X.")
    }
    guard (200...299).contains(http.statusCode) else {
      throw SocialOAuthError.providerError(extractXError(data) ?? "X analytics HTTP \(http.statusCode)")
    }

    struct XTweetMetricsResponse: Decodable {
      struct PublicMetrics: Decodable {
        let retweet_count: Int?
        let reply_count: Int?
        let like_count: Int?
        let quote_count: Int?
        let bookmark_count: Int?
        let impression_count: Int?
      }
      struct NonPublicMetrics: Decodable {
        let impression_count: Int?
      }
      struct TweetData: Decodable {
        let public_metrics: PublicMetrics?
        let non_public_metrics: NonPublicMetrics?
        let organic_metrics: NonPublicMetrics?
      }
      let data: TweetData?
    }

    let decoded = try JSONDecoder().decode(XTweetMetricsResponse.self, from: data)
    guard let tweet = decoded.data else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .deletedRemotely, analyticsState: .unavailable, isProcessing: false, errorMessage: "X post data unavailable.")
    }

    let impressions = tweet.non_public_metrics?.impression_count
      ?? tweet.organic_metrics?.impression_count
      ?? tweet.public_metrics?.impression_count

    let metrics: [MetricKey: Int?] = [
      .impressions: impressions,
      .likes: tweet.public_metrics?.like_count,
      .replies: tweet.public_metrics?.reply_count,
      .reposts: tweet.public_metrics?.retweet_count,
      .quotes: tweet.public_metrics?.quote_count,
      .saves: tweet.public_metrics?.bookmark_count,
    ]

    return AnalyticsFetchOutcome(
      metrics: metrics,
      periodKind: .cumulative,
      remoteStatus: .live,
      analyticsState: .active,
      isProcessing: false,
      errorMessage: nil
    )
  }

  static let composerURL = URL(string: "https://x.com/compose/post")!
  // Leave room for cookies and redirects. This is a conservative URL budget, independent of X's post limits.
  private static let maxIntentBytes = 2_048

  /// Oversized intents can trigger HTTP 431. Open the empty composer for clipboard sharing instead.
  static func shareURL(for composition: PlatformCompositionSnapshot) -> URL? {
    let text = composedText(for: composition)
    guard composition.platform == .x, !text.isEmpty else { return nil }
    guard text.utf8.count <= maxIntentBytes else { return composerURL }
    var components = URLComponents()
    components.scheme = "https"
    components.host = "x.com"
    components.path = "/intent/tweet"
    components.queryItems = [URLQueryItem(name: "text", value: text)]
    // Form-style query decoders interpret a literal plus as a space.
    components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    guard let url = components.url, url.absoluteString.utf8.count <= maxIntentBytes else { return composerURL }
    return url
  }

  static func composedText(for composition: PlatformCompositionSnapshot) -> String {
    BrowserSharePlan.composedText(for: composition, characterLimit: composition.captionLimit)
  }

  private func uploadImageMedia(fileURL: URL, mimeType: String, token: String) async throws -> String {
    let fileData = try Data(contentsOf: fileURL)
    let boundary = "FineText-\(UUID().uuidString)"
    var body = Data()
    body.append(Data("--\(boundary)\r\n".utf8))
    body.append(Data("Content-Disposition: form-data; name=\"media_category\"\r\n\r\ntweet_image\r\n".utf8))
    body.append(Data("--\(boundary)\r\n".utf8))
    body.append(Data("Content-Disposition: form-data; name=\"media\"; filename=\"\(fileURL.lastPathComponent)\"\r\n".utf8))
    body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
    body.append(fileData)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))

    var req = URLRequest(url: URL(string: "https://api.x.com/2/media/upload")!)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    req.httpBody = body

    let (data, response) = try await URLSession.shared.data(for: req)
    guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
      throw SocialOAuthError.providerError("X media upload failed.")
    }
    struct MediaUploadResp: Decodable {
      struct DataObj: Decodable { let id: String }
      let data: DataObj?
      let media_id_string: String?
    }
    let decoded = try JSONDecoder().decode(MediaUploadResp.self, from: data)
    guard let id = decoded.data?.id ?? decoded.media_id_string else {
      throw SocialOAuthError.providerError("X media upload response missing media ID.")
    }
    return id
  }

  private func extractXError(_ data: Data) -> String? {
    struct XErr: Decodable { let detail: String?; let title: String? }
    if let err = try? JSONDecoder().decode(XErr.self, from: data) {
      return err.detail ?? err.title
    }
    return nil
  }
}
