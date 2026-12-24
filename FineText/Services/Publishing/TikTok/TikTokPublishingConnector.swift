import Foundation

/// TikTok Content Posting API connector: respects audit/approval state with export-only fallback.
struct TikTokPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .tiktok

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .tiktok,
      supportedMediaKinds: [.video, .renderedVideo, .image],
      requiresCompanionBackend: true,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Direct publishing requires TikTok Content Posting API audit approval (via companion broker). Export-only mode remains available while audit is pending.",
      oauthAuthorizeURL: "https://www.tiktok.com/v2/auth/authorize/",
      officialDocsURL: "https://developers.tiktok.com/doc/content-posting-api-get-started/",
      nativeMetrics: MetricKey.nativeKeys(for: .tiktok)
    )
  }

  func validate(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot?
  ) -> [CompositionValidationIssue] {
    var issues: [CompositionValidationIssue] = []
    if let account, !account.publishingPermission.canDirectPublish {
      let msg = account.publishingPermission == .auditPending || account.publishingPermission == .exportOnly
        ? "TikTok direct publishing is awaiting API audit approval. Export this post for manual upload instead."
        : "TikTok account requires reconnection."
      issues.append(.init(severity: .blocker, code: "export_only", message: msg, suggestedAction: "Export TikTok"))
    }
    if mediaAssets.isEmpty {
      issues.append(.init(severity: .blocker, code: "media_required", message: "TikTok requires a vertical video or photo attachment.", suggestedAction: "Attach Video"))
    }
    if let limit = composition.captionLimit, composition.caption.trimmed.count > limit {
      issues.append(.init(severity: .blocker, code: "length", message: "Shorten the TikTok caption to \(limit) characters, including references.", suggestedAction: "Shorten caption"))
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
      return PublishOutcome(
        state: .rejected,
        remotePostID: nil,
        remotePostURL: nil,
        errorMessage: "TikTok direct publishing is not yet approved for this account. Use Export TikTok."
      )
    }

    if account.isSimulated {
      let postID = "tt_\(idempotencyKey.prefix(10))"
      let handle = account.handle.replacingOccurrences(of: "@", with: "")
      return PublishOutcome(
        state: .published,
        remotePostID: postID,
        remotePostURL: "https://www.tiktok.com/@\(handle)/video/\(postID)",
        errorMessage: nil
      )
    }

    guard let videoAsset = mediaAssets.first(where: { $0.kind.isVideoCompatible }) else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "TikTok direct publish requires a video file.")
    }
    let videoURL = videoAsset.localFileURL
    guard FileManager.default.fileExists(atPath: videoURL.path) else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "Local video file not found.")
    }

    let token: String
    do {
      token = try await SocialOAuthService.validAccessToken(for: account)
    } catch {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: error.localizedDescription)
    }

    let fileData = try Data(contentsOf: videoURL)
    let privacy = composition.visibility == .publicPost ? "PUBLIC_TO_EVERYONE" : "SELF_ONLY"
    let initBody: [String: Any] = [
      "post_info": [
        "title": composition.caption.trimmed,
        "privacy_level": privacy,
      ],
      "source_info": [
        "source": "FILE_UPLOAD",
        "video_size": fileData.count,
        "chunk_size": fileData.count,
        "total_chunk_count": 1,
      ],
    ]

    var initReq = URLRequest(url: URL(string: "https://open.tiktokapis.com/v2/post/publish/video/init/")!)
    initReq.httpMethod = "POST"
    initReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    initReq.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
    initReq.httpBody = try JSONSerialization.data(withJSONObject: initBody)

    let (initData, initResp) = try await URLSession.shared.data(for: initReq)
    guard let initHTTP = initResp as? HTTPURLResponse else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Invalid response from TikTok init.")
    }
    if initHTTP.statusCode == 401 || initHTTP.statusCode == 403 {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "TikTok authorization expired.")
    }
    guard (200...299).contains(initHTTP.statusCode) else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "TikTok rejected publish init (HTTP \(initHTTP.statusCode)).")
    }

    struct TTInitResp: Decodable {
      struct DataObj: Decodable {
        let publish_id: String
        let upload_url: String
      }
      let data: DataObj?
    }
    guard let initObj = try JSONDecoder().decode(TTInitResp.self, from: initData).data,
          let uploadURL = URL(string: initObj.upload_url) else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "TikTok init response missing upload URL.")
    }

    var putReq = URLRequest(url: uploadURL)
    putReq.httpMethod = "PUT"
    putReq.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
    putReq.setValue("\(fileData.count)", forHTTPHeaderField: "Content-Length")
    putReq.setValue("bytes 0-\(fileData.count - 1)/\(fileData.count)", forHTTPHeaderField: "Content-Range")
    let (_, putResp) = try await URLSession.shared.upload(for: putReq, from: fileData)
    guard let putHTTP = putResp as? HTTPURLResponse, (200...299).contains(putHTTP.statusCode) else {
      return PublishOutcome(state: .needsVerification, remotePostID: initObj.publish_id, remotePostURL: nil, errorMessage: "TikTok video upload interrupted.")
    }

    return PublishOutcome(
      state: .processing,
      remotePostID: initObj.publish_id,
      remotePostURL: nil,
      errorMessage: "Uploaded to TikTok; processing status can be checked via Verify."
    )
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    guard let remotePostID else {
      return PublishOutcome(state: .processing, remotePostID: nil, remotePostURL: nil, errorMessage: "TikTok is processing uploaded media.")
    }
    if account.isSimulated {
      return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.tiktok.com/video/\(remotePostID)", errorMessage: nil)
    }

    let token = try await SocialOAuthService.validAccessToken(for: account)
    var req = URLRequest(url: URL(string: "https://open.tiktokapis.com/v2/post/publish/status/fetch/")!)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: ["publish_id": remotePostID])

    let (data, resp) = try await URLSession.shared.data(for: req)
    guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
      return PublishOutcome(state: .needsVerification, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "Unable to check TikTok publish status.")
    }
    struct TTStatusResp: Decodable {
      struct DataObj: Decodable { let status: String?; let publicaly_available_post_id: [String]? }
      let data: DataObj?
    }
    let statusObj = try? JSONDecoder().decode(TTStatusResp.self, from: data).data
    switch statusObj?.status {
    case "PUBLISH_COMPLETE":
      let finalID = statusObj?.publicaly_available_post_id?.first ?? remotePostID
      let handle = account.handle.replacingOccurrences(of: "@", with: "")
      return PublishOutcome(state: .published, remotePostID: finalID, remotePostURL: "https://www.tiktok.com/@\(handle)/video/\(finalID)", errorMessage: nil)
    case "FAILED":
      return PublishOutcome(state: .rejected, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "TikTok reported publish failure.")
    default:
      return PublishOutcome(state: .processing, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "TikTok is still processing the upload.")
    }
  }

  func fetchAnalytics(remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    guard account.analyticsPermission.canCollectAnalytics else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: "TikTok analytics access pending.")
    }

    if account.isSimulated {
      let views = max(100, Int(hoursSincePublish * 340))
      return AnalyticsFetchOutcome(
        metrics: [
          .views: views,
          .likes: views / 11,
          .comments: views / 105,
          .shares: views / 80,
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

    var req = URLRequest(url: URL(string: "https://open.tiktokapis.com/v2/video/query/?fields=id,view_count,like_count,comment_count,share_count")!)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: ["filters": ["video_ids": [remotePostID]]])

    let (data, resp) = try await URLSession.shared.data(for: req)
    guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    if http.statusCode == 401 || http.statusCode == 403 {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: "TikTok authorization expired.")
    }
    guard (200...299).contains(http.statusCode) else {
      throw SocialOAuthError.providerError("TikTok video query HTTP \(http.statusCode)")
    }

    struct TTVideoQueryResp: Decodable {
      struct DataObj: Decodable {
        struct Video: Decodable {
          let id: String?
          let view_count: Int?
          let like_count: Int?
          let comment_count: Int?
          let share_count: Int?
        }
        let videos: [Video]?
      }
      let data: DataObj?
    }
    guard let video = try JSONDecoder().decode(TTVideoQueryResp.self, from: data).data?.videos?.first else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: "TikTok video metrics not available yet.")
    }

    return AnalyticsFetchOutcome(
      metrics: [
        .views: video.view_count,
        .likes: video.like_count,
        .comments: video.comment_count,
        .shares: video.share_count,
      ],
      periodKind: .cumulative,
      remoteStatus: .live,
      analyticsState: .active,
      isProcessing: false,
      errorMessage: nil
    )
  }
}
