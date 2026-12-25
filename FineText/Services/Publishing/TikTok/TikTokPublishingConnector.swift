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
    return try await PostServer.publish(composition, mediaAssets: mediaAssets, account: account, key: idempotencyKey)
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    if !account.isSimulated {
      return try await PostServer.verify(idempotencyKey, remoteID: remotePostID, account: account)
    }
    guard let remotePostID else {
      return PublishOutcome(state: .processing, remotePostID: nil, remotePostURL: nil, errorMessage: "TikTok is processing uploaded media.")
    }
    return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.tiktok.com/video/\(remotePostID)", errorMessage: nil)
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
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
    let observation: PostServer.Observation = try await PostServer.observe(
      postID: postID, remoteID: remotePostID, publishedAt: .now.addingTimeInterval(-hoursSincePublish * 3600), account: account)
    return AnalyticsFetchOutcome(metrics: observation.values, periodKind: .cumulative, remoteStatus: .live,
                                 analyticsState: .active, isProcessing: false, errorMessage: nil,
                                 capturedAt: Date(timeIntervalSince1970: observation.capturedAt))
  }
}
