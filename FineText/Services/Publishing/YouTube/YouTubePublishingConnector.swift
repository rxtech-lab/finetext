import Foundation

/// YouTube Data API v3 & Analytics connector: requires a video asset for standard uploads.
struct YouTubePublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .youtube

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .youtube,
      supportedMediaKinds: [.video, .renderedVideo, .image], // Image allowed only as thumbnail
      requiresCompanionBackend: true,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Sign in with Google to publish videos through FineText. Requires a video file and YouTube upload quota.",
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
    guard mediaAssets.contains(where: { $0.kind.isVideoCompatible }) else {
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
    return try await PostServer.publish(composition, mediaAssets: mediaAssets, account: account, key: idempotencyKey)
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    if !account.isSimulated {
      return try await PostServer.verify(idempotencyKey, remoteID: remotePostID, account: account)
    }
    guard let remotePostID else {
      return PublishOutcome(state: .processing, remotePostID: nil, remotePostURL: nil, errorMessage: "YouTube is still processing the uploaded video.")
    }
    return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.youtube.com/watch?v=\(remotePostID)", errorMessage: nil)
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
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
    let observation: PostServer.Observation = try await PostServer.observe(
      postID: postID, remoteID: remotePostID, publishedAt: .now.addingTimeInterval(-hoursSincePublish * 3600), account: account)
    return AnalyticsFetchOutcome(metrics: observation.values, periodKind: .cumulative, remoteStatus: .live,
                                 analyticsState: .active, isProcessing: false, errorMessage: nil,
                                 capturedAt: Date(timeIntervalSince1970: observation.capturedAt))
  }
}
