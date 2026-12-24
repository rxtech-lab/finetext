import Foundation

/// YouTube Data API v3 & Analytics connector: requires a video asset for standard uploads.
struct YouTubePublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .youtube

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .youtube,
      supportedMediaKinds: [.video, .renderedVideo, .image], // Image allowed only as thumbnail
      requiresCompanionBackend: false,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Direct desktop Google OAuth PKCE (no backend required). Requires a video file and YouTube upload quota.",
      oauthAuthorizeURL: "https://accounts.google.com/o/oauth2/v2/auth",
      officialDocsURL: "https://developers.google.com/youtube/v3/docs/videos/insert",
      nativeMetrics: MetricKey.nativeKeys(for: .youtube)
    )
  }

  func validate(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot?
  ) -> [CompositionValidationIssue] {
    var issues: [CompositionValidationIssue] = []
    if let account, !account.publishingPermission.canDirectPublish {
      issues.append(.init(severity: .blocker, code: "auth", message: "YouTube channel requires Google OAuth authorization.", suggestedAction: "Reconnect YouTube"))
    }
    let hasVideo = mediaAssets.contains { $0.kind.isVideoCompatible }
    if !hasVideo {
      let hasOnlyImages = !mediaAssets.isEmpty && mediaAssets.allSatisfy { $0.kind == .image }
      let message = hasOnlyImages
        ? "YouTube does not support direct image-only uploads. Render this image into a video or attach a video file."
        : "YouTube requires a rendered or imported video file before publishing."
      issues.append(.init(severity: .blocker, code: "video_required", message: message, suggestedAction: "Attach Video"))
    }
    if composition.title.trimmed.isEmpty && composition.caption.trimmed.isEmpty {
      issues.append(.init(severity: .blocker, code: "title_required", message: "YouTube uploads require a video title.", suggestedAction: "Add Title"))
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
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "Google OAuth token expired.")
    }
    guard let videoAsset = mediaAssets.first(where: { $0.kind.isVideoCompatible }) else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "YouTube upload rejected: missing video file.")
    }

    if account.isSimulated {
      let videoID = "yt_\(idempotencyKey.prefix(10))"
      return PublishOutcome(
        state: .published,
        remotePostID: videoID,
        remotePostURL: "https://www.youtube.com/watch?v=\(videoID)",
        errorMessage: nil
      )
    }

    let videoURL = videoAsset.localFileURL
    guard FileManager.default.fileExists(atPath: videoURL.path) else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "Local video file not found at \(videoAsset.relativeFilePath).")
    }

    let token: String
    do {
      token = try await SocialOAuthService.validAccessToken(for: account)
    } catch {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: error.localizedDescription)
    }

    let attrs = try FileManager.default.attributesOfItem(atPath: videoURL.path)
    let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
    let mimeType = videoAsset.mimeType.hasPrefix("video/") ? videoAsset.mimeType : "video/mp4"

    // Step 1: Initiate YouTube resumable upload session
    let privacy: String = switch composition.visibility {
    case .publicPost: "public"
    case .unlisted, .followersOnly: "unlisted"
    case .privatePost: "private"
    }
    let resolvedTitle = String((composition.title.trimmed.isEmpty ? composition.caption.trimmed : composition.title.trimmed).prefix(100))
    // Older posts saved the same text in both fields.
    let intro = composition.descriptionText.trimmed == composition.caption.trimmed ? "" : composition.descriptionText.trimmed
    let resolvedDescription = [intro, composition.caption.trimmed, composition.hashtags.joined(separator: " ")]
      .filter { !$0.isEmpty }
      .joined(separator: "\n\n")
    let tags = composition.hashtags.map { $0.replacingOccurrences(of: "#", with: "") }.filter { !$0.isEmpty }

    let metadata: [String: Any] = [
      "snippet": [
        "title": resolvedTitle,
        "description": resolvedDescription,
        "tags": tags,
      ],
      "status": [
        "privacyStatus": privacy,
      ],
    ]

    var initReq = URLRequest(url: URL(string: "https://www.googleapis.com/upload/youtube/v3/videos?uploadType=resumable&part=snippet,status")!)
    initReq.httpMethod = "POST"
    initReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    initReq.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
    initReq.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
    initReq.setValue("\(fileSize)", forHTTPHeaderField: "X-Upload-Content-Length")
    initReq.httpBody = try JSONSerialization.data(withJSONObject: metadata)

    let (initData, initResp) = try await URLSession.shared.data(for: initReq)
    guard let initHTTP = initResp as? HTTPURLResponse else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Invalid response from YouTube upload endpoint.")
    }
    if initHTTP.statusCode == 401 || initHTTP.statusCode == 403 {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: extractGoogleError(initData) ?? "YouTube upload authorization expired.")
    }
    guard (200...299).contains(initHTTP.statusCode),
          let uploadLocation = initHTTP.value(forHTTPHeaderField: "Location"),
          let uploadURL = URL(string: uploadLocation) else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: extractGoogleError(initData) ?? "YouTube rejected upload init (HTTP \(initHTTP.statusCode)).")
    }

    // Step 2: Stream local video bytes to resumable upload URL
    var uploadReq = URLRequest(url: uploadURL)
    uploadReq.httpMethod = "PUT"
    uploadReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
    uploadReq.setValue("\(fileSize)", forHTTPHeaderField: "Content-Length")

    let (uploadData, uploadResp) = try await URLSession.shared.upload(for: uploadReq, fromFile: videoURL)
    guard let uploadHTTP = uploadResp as? HTTPURLResponse, (200...299).contains(uploadHTTP.statusCode) else {
      let code = (uploadResp as? HTTPURLResponse)?.statusCode ?? 0
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: extractGoogleError(uploadData) ?? "YouTube video upload interrupted (HTTP \(code)).")
    }

    struct YTUploadResponse: Decodable { let id: String }
    let uploaded = try JSONDecoder().decode(YTUploadResponse.self, from: uploadData)
    return PublishOutcome(
      state: .published,
      remotePostID: uploaded.id,
      remotePostURL: "https://www.youtube.com/watch?v=\(uploaded.id)",
      errorMessage: nil
    )
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    guard let remotePostID else {
      return PublishOutcome(state: .processing, remotePostID: nil, remotePostURL: nil, errorMessage: "YouTube is still processing the uploaded video.")
    }
    if account.isSimulated {
      return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.youtube.com/watch?v=\(remotePostID)", errorMessage: nil)
    }

    let token = try await SocialOAuthService.validAccessToken(for: account)
    var req = URLRequest(url: URL(string: "https://www.googleapis.com/youtube/v3/videos?part=status,processingDetails&id=\(remotePostID)")!)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await URLSession.shared.data(for: req)
    guard let http = response as? HTTPURLResponse else {
      return PublishOutcome(state: .needsVerification, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "Invalid response checking YouTube status.")
    }
    if http.statusCode == 401 {
      return PublishOutcome(state: .authorizationExpired, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "Google OAuth token expired.")
    }
    struct YTStatusResponse: Decodable {
      struct Item: Decodable {
        struct Status: Decodable { let uploadStatus: String? }
        struct Processing: Decodable { let processingStatus: String? }
        let status: Status?
        let processingDetails: Processing?
      }
      let items: [Item]?
    }
    let item = try? JSONDecoder().decode(YTStatusResponse.self, from: data).items?.first
    let uploadStatus = item?.status?.uploadStatus ?? ""
    if uploadStatus == "rejected" || uploadStatus == "failed" {
      return PublishOutcome(state: .rejected, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "YouTube video processing \(uploadStatus).")
    }
    if item?.processingDetails?.processingStatus == "processing" || uploadStatus == "uploaded" {
      return PublishOutcome(state: .processing, remotePostID: remotePostID, remotePostURL: "https://www.youtube.com/watch?v=\(remotePostID)", errorMessage: "YouTube is still processing the video.")
    }
    return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.youtube.com/watch?v=\(remotePostID)", errorMessage: nil)
  }

  func fetchAnalytics(remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    guard account.analyticsPermission.canCollectAnalytics else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: "YouTube Analytics scope not enabled.")
    }

    if account.isSimulated {
      let views = max(60, Int(hoursSincePublish * 260))
      return AnalyticsFetchOutcome(
        metrics: [
          .views: views,
          .likes: views / 15,
          .comments: views / 120,
          .watchTimeSeconds: views * 42,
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

    // 1. Real-time statistics via YouTube Data API v3
    var statsReq = URLRequest(url: URL(string: "https://www.googleapis.com/youtube/v3/videos?part=statistics,status&id=\(remotePostID)")!)
    statsReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let (statsData, statsResp) = try await URLSession.shared.data(for: statsReq)
    guard let statsHTTP = statsResp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    if statsHTTP.statusCode == 401 || statsHTTP.statusCode == 403 {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: extractGoogleError(statsData) ?? "Google OAuth token expired.")
    }
    guard (200...299).contains(statsHTTP.statusCode) else {
      throw SocialOAuthError.providerError(extractGoogleError(statsData) ?? "YouTube Data API HTTP \(statsHTTP.statusCode)")
    }

    struct YTVideoStatsResponse: Decodable {
      struct Item: Decodable {
        struct Statistics: Decodable {
          let viewCount: String?
          let likeCount: String?
          let commentCount: String?
        }
        let statistics: Statistics?
      }
      let items: [Item]?
    }
    guard let item = try JSONDecoder().decode(YTVideoStatsResponse.self, from: statsData).items?.first else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .deletedRemotely, analyticsState: .unavailable, isProcessing: false, errorMessage: "Video not found on YouTube.")
    }

    let views = item.statistics?.viewCount.flatMap(Int.init)
    let likes = item.statistics?.likeCount.flatMap(Int.init)
    let comments = item.statistics?.commentCount.flatMap(Int.init)

    // 2. Watch time via YouTube Analytics API v2 (optional — has 24-48h reporting lag)
    let watchTimeSeconds = await fetchWatchTimeSeconds(videoID: remotePostID, hoursSincePublish: hoursSincePublish, token: token)

    return AnalyticsFetchOutcome(
      metrics: [
        .views: views,
        .likes: likes,
        .comments: comments,
        .watchTimeSeconds: watchTimeSeconds,
      ],
      periodKind: .cumulative,
      remoteStatus: .live,
      analyticsState: .active,
      isProcessing: false,
      errorMessage: nil
    )
  }

  // MARK: - Private Helpers

  private func fetchWatchTimeSeconds(videoID: String, hoursSincePublish: Double, token: String) async -> Int? {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"

    let now = Date.now
    let publishedApprox = now.addingTimeInterval(-max(hoursSincePublish, 24) * 3600 - 86400)
    let startDate = formatter.string(from: publishedApprox)
    let endDate = formatter.string(from: now)

    var comps = URLComponents(string: "https://youtubeanalytics.googleapis.com/v2/reports")!
    comps.queryItems = [
      URLQueryItem(name: "ids", value: "channel==MINE"),
      URLQueryItem(name: "startDate", value: startDate),
      URLQueryItem(name: "endDate", value: endDate),
      URLQueryItem(name: "metrics", value: "estimatedMinutesWatched"),
      URLQueryItem(name: "filters", value: "video==\(videoID)"),
    ]
    guard let url = comps.url else { return nil }
    var req = URLRequest(url: url)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          let http = resp as? HTTPURLResponse,
          (200...299).contains(http.statusCode) else {
      return nil
    }
    struct YTAnalyticsReport: Decodable {
      let rows: [[Double]]?
    }
    guard let minutes = try? JSONDecoder().decode(YTAnalyticsReport.self, from: data).rows?.first?.first else {
      return nil
    }
    return Int(minutes * 60)
  }

  private func extractGoogleError(_ data: Data) -> String? {
    struct GoogleErr: Decodable {
      struct Inner: Decodable { let message: String? }
      let error: Inner?
    }
    return (try? JSONDecoder().decode(GoogleErr.self, from: data))?.error?.message
  }
}
