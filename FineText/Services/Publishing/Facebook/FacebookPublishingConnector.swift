import Foundation

/// Facebook Pages API connector: targets managed Pages (personal profiles remain outside scope).
struct FacebookPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .facebook

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .facebook,
      supportedMediaKinds: [.image, .video, .renderedVideo],
      requiresCompanionBackend: true,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Share in your browser without connecting Facebook (caption copied automatically). Direct publishing targets managed Facebook Pages (via companion broker).",
      nativeMetrics: MetricKey.nativeKeys(for: .facebook)
    )
  }

  func validate(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot?
  ) -> [CompositionValidationIssue] {
    var issues: [CompositionValidationIssue] = []
    if let account {
      if !account.publishingPermission.canDirectPublish {
        issues.append(.init(severity: .blocker, code: "auth", message: "Facebook Page publishing permission is required.", suggestedAction: "Reconnect Page"))
      }
      if account.accountKind.lowercased().contains("personal") {
        issues.append(.init(severity: .blocker, code: "page_only", message: "Facebook publishing only supports managed Pages, not personal profiles.", suggestedAction: "Select Managed Page"))
      }
    }
    if Self.composedText(for: composition).isEmpty && mediaAssets.isEmpty {
      let message = account == nil ? "Add text or media to share on Facebook in your browser." : "Facebook post needs text or media."
      issues.append(.init(severity: .blocker, code: "empty", message: message, suggestedAction: "Add Post Text"))
    }
    return issues
  }

  /// Meta removed `quote` text prefill from sharer.php; open Facebook in browser after copying the caption.
  static func shareURL(for composition: PlatformCompositionSnapshot, hasMedia: Bool = false) -> URL? {
    guard composition.platform == .facebook else { return nil }
    guard !composedText(for: composition).isEmpty || hasMedia else { return nil }
    return URL(string: "https://www.facebook.com/")
  }

  static func composedText(for composition: PlatformCompositionSnapshot) -> String {
    BrowserSharePlan.composedText(for: composition, characterLimit: 63206)
  }

  func publish(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot,
    idempotencyKey: String
  ) async throws -> PublishOutcome {
    guard account.publishingPermission.canDirectPublish else {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "Facebook Page token expired.")
    }

    if account.isSimulated {
      let postID = "fb_\(idempotencyKey.prefix(10))"
      return PublishOutcome(
        state: .published,
        remotePostID: postID,
        remotePostURL: "https://www.facebook.com/permalink.php?story_fbid=\(postID)",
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
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Check Facebook Page feed to verify post status.")
    }
    return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.facebook.com/permalink.php?story_fbid=\(remotePostID)", errorMessage: nil)
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    guard account.analyticsPermission.canCollectAnalytics else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: "Page insights access missing.")
    }

    if account.isSimulated {
      let reach = max(30, Int(hoursSincePublish * 110))
      return AnalyticsFetchOutcome(
        metrics: [
          .reach: reach,
          .reactions: reach / 16,
          .comments: reach / 75,
          .shares: reach / 95,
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
