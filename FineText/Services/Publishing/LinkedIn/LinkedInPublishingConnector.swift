import Foundation

/// LinkedIn Posts API connector with independent member/organization analytics qualification.
struct LinkedInPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .linkedin
  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .linkedin,
      supportedMediaKinds: [.image, .video, .renderedVideo],
      requiresCompanionBackend: true,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Share in your browser without connecting LinkedIn. Direct publishing and post statistics require separate LinkedIn API permissions (via companion broker).",
      nativeMetrics: MetricKey.nativeKeys(for: .linkedin)
    )
  }

  func validate(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot?
  ) -> [CompositionValidationIssue] {
    var issues: [CompositionValidationIssue] = []
    if let account, !account.publishingPermission.canDirectPublish {
      issues.append(.init(severity: .blocker, code: "auth", message: "LinkedIn publishing permission missing.", suggestedAction: "Reconnect LinkedIn"))
    }
    if account != nil, let message = LinkedInMediaUpload.validate(mediaAssets, selected: composition.mediaAssetIDs) {
      issues.append(.init(severity: .blocker, code: "media", message: message, suggestedAction: "Choose Media"))
    }
    if Self.composedText(for: composition).isEmpty && (account == nil || mediaAssets.isEmpty) {
      let message = account == nil ? "Add post text to share on LinkedIn in your browser." : "Add text or media to your LinkedIn post."
      issues.append(.init(severity: .blocker, code: "empty", message: message, suggestedAction: "Add Post Copy"))
    }
    if composition.caption.count > 3000 {
      issues.append(.init(severity: account == nil ? .warning : .blocker, code: "length", message: "LinkedIn post exceeds 3,000 characters.", suggestedAction: "Shorten Post"))
    }
    if let account, !account.analyticsPermission.canCollectAnalytics {
      issues.append(.init(severity: .info, code: "analytics_separate", message: "Publishing is ready. Analytics tracking is currently unavailable for this LinkedIn account.", suggestedAction: nil))
    }
    return issues
  }

  /// Opens LinkedIn's web post composer with prefilled text. FineText also copies the caption as a backup.
  static func shareURL(for composition: PlatformCompositionSnapshot) -> URL? {
    let text = composedText(for: composition)
    guard composition.platform == .linkedin, !text.isEmpty else { return nil }
    var components = URLComponents()
    components.scheme = "https"
    components.host = "www.linkedin.com"
    components.path = "/feed/"
    components.queryItems = [
      URLQueryItem(name: "shareActive", value: "true"),
      URLQueryItem(name: "text", value: text),
    ]
    components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return components.url
  }

  static func composedText(for composition: PlatformCompositionSnapshot) -> String {
    BrowserSharePlan.composedText(for: composition, characterLimit: 3000)
  }

  func publish(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot,
    idempotencyKey: String
  ) async throws -> PublishOutcome {
    guard account.publishingPermission.canDirectPublish else {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "LinkedIn authorization expired.")
    }

    if let issue = validate(composition: composition, mediaAssets: mediaAssets, account: account)
      .first(where: { $0.severity == .blocker }) {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: issue.message)
    }
    if account.isSimulated {
      let postID = "urn:li:share:\(idempotencyKey.prefix(10))"
      return PublishOutcome(
        state: .published,
        remotePostID: postID,
        remotePostURL: "https://www.linkedin.com/feed/update/\(postID)/",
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
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Confirm post presence on LinkedIn before resubmitting.")
    }
    return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.linkedin.com/feed/update/\(remotePostID)/", errorMessage: nil)
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    guard account.analyticsPermission.canCollectAnalytics else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: "LinkedIn analytics permission not granted.")
    }

    if account.isSimulated {
      let impressions = max(50, Int(hoursSincePublish * 180))
      return AnalyticsFetchOutcome(
        metrics: [
          .impressions: impressions,
          .reactions: impressions / 22,
          .comments: impressions / 110,
          .reposts: impressions / 160,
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
