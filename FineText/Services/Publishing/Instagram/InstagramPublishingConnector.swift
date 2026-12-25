import Foundation

/// Instagram Graph API connector: eligible professional accounts, images, carousels, and supported video.
struct InstagramPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .instagram

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .instagram,
      supportedMediaKinds: [.image, .video, .renderedVideo],
      requiresCompanionBackend: true,
      requiresHostedMedia: true,
      isMetered: false,
      availabilityNote: "Share in your browser without connecting Instagram (caption copied automatically). Direct publishing requires an eligible Instagram Professional account and hosted media URLs.",
      nativeMetrics: MetricKey.nativeKeys(for: .instagram)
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
        issues.append(.init(severity: .blocker, code: "auth", message: "Instagram publishing access requires attention (\(account.publishingPermission.displayName)).", suggestedAction: "Reconnect Instagram"))
      }
      if account.accountKind.lowercased().contains("personal") {
        issues.append(.init(severity: .blocker, code: "account_type", message: "Instagram direct publishing requires a Professional (Business or Creator) account.", suggestedAction: "Switch to Professional Account"))
      }
    }
    let visual = mediaAssets.filter { $0.kind == .image || $0.kind.isVideoCompatible }
    if account != nil {
      if visual.isEmpty {
        issues.append(.init(severity: .blocker, code: "media_required", message: "Instagram posts require at least one image or video.", suggestedAction: "Attach Media"))
      }
    } else {
      if Self.composedText(for: composition).isEmpty && visual.isEmpty {
        issues.append(.init(severity: .blocker, code: "empty", message: "Add a caption or attach media to share on Instagram in your browser.", suggestedAction: "Add Caption"))
      } else if visual.isEmpty {
        issues.append(.init(severity: .info, code: "media_required", message: "Instagram requires an image or video when creating your post in the browser.", suggestedAction: "Attach Media"))
      }
    }
    if composition.caption.count > 2200 {
      issues.append(.init(severity: account == nil ? .warning : .blocker, code: "length", message: "Instagram caption exceeds 2,200 characters.", suggestedAction: "Shorten Caption"))
    }
    return issues
  }

  /// Instagram web does not accept URL parameters for post creation; copy caption and open Instagram.
  static func shareURL(for composition: PlatformCompositionSnapshot, hasMedia: Bool = false) -> URL? {
    guard composition.platform == .instagram else { return nil }
    guard !composedText(for: composition).isEmpty || hasMedia else { return nil }
    return URL(string: "https://www.instagram.com/")
  }

  static func composedText(for composition: PlatformCompositionSnapshot) -> String {
    BrowserSharePlan.composedText(for: composition, characterLimit: 2200)
  }

  func publish(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot,
    idempotencyKey: String
  ) async throws -> PublishOutcome {
    guard account.publishingPermission.canDirectPublish else {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "Instagram publishing access expired.")
    }

    if account.isSimulated {
      let postID = "ig_\(idempotencyKey.prefix(10))"
      return PublishOutcome(
        state: .published,
        remotePostID: postID,
        remotePostURL: "https://www.instagram.com/p/\(postID)/",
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
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "Instagram media container was not created.")
    }
    return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.instagram.com/p/\(remotePostID)/", errorMessage: nil)
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    if account.analyticsPermission == .expired {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: "Instagram insights authorization expired.")
    }
    guard account.analyticsPermission.canCollectAnalytics else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: "Instagram insights unavailable.")
    }

    if account.isSimulated {
      let views = max(40, Int(hoursSincePublish * 210))
      return AnalyticsFetchOutcome(
        metrics: [
          .views: views,
          .reach: Int(Double(views) * 0.82),
          .likes: views / 12,
          .comments: views / 85,
          .shares: views / 60,
          .saves: views / 40,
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
