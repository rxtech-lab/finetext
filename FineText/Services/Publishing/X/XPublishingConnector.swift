import Foundation

/// X (Twitter) API v2 connector: text, images, video; metered impressions & engagement metrics.
struct XPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .x

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .x,
      supportedMediaKinds: [.image, .video, .renderedVideo],
      requiresCompanionBackend: true,
      requiresHostedMedia: false,
      isMetered: true,
      availabilityNote: "Share in your browser without connecting X. Direct publishing and analytics use the metered X API.",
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
    return try await PostServer.publish(composition, mediaAssets: mediaAssets, account: account, key: idempotencyKey)
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    if !account.isSimulated {
      return try await PostServer.verify(idempotencyKey, remoteID: remotePostID, account: account)
    }
    guard let remotePostID else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Unable to confirm remote status without an X post ID.")
    }
    let handle = account.handle.replacingOccurrences(of: "@", with: "")
    return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://x.com/\(handle)/status/\(remotePostID)", errorMessage: nil)
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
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
    let observation: PostServer.Observation = try await PostServer.observe(
      postID: postID, remoteID: remotePostID, publishedAt: .now.addingTimeInterval(-hoursSincePublish * 3600), account: account)
    return AnalyticsFetchOutcome(metrics: observation.values, periodKind: .cumulative, remoteStatus: .live,
                                 analyticsState: .active, isProcessing: false, errorMessage: nil,
                                 capturedAt: Date(timeIntervalSince1970: observation.capturedAt))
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
}
