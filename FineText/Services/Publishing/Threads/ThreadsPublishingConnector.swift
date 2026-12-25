import Foundation

/// Meta Threads API connector: text, images, video, carousels, and post insights.
struct ThreadsPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .threads

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .threads,
      supportedMediaKinds: [.image, .video, .renderedVideo],
      requiresCompanionBackend: true,
      requiresHostedMedia: true,
      isMetered: false,
      availabilityNote: "Share in your browser via Threads Web Intents without connecting Threads. Direct publishing and insights use the Meta Threads API (via companion broker).",
      nativeMetrics: MetricKey.nativeKeys(for: .threads)
    )
  }

  func validate(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot?
  ) -> [CompositionValidationIssue] {
    var issues: [CompositionValidationIssue] = []
    if let account, !account.publishingPermission.canDirectPublish {
      issues.append(.init(severity: .blocker, code: "auth", message: "Threads account requires authorization.", suggestedAction: "Reconnect Threads"))
    }
    if composition.caption.count > 500 {
      issues.append(.init(severity: account == nil ? .warning : .blocker, code: "length", message: "Threads post exceeds 500 characters (\(composition.caption.count)/500).", suggestedAction: "Shorten Caption"))
    }
    if Self.composedText(for: composition).isEmpty && (account == nil || mediaAssets.isEmpty) {
      let message = account == nil ? "Add a caption to share on Threads in your browser." : "Add text or at least one image/video for Threads."
      issues.append(.init(severity: .blocker, code: "empty", message: message, suggestedAction: "Add Caption"))
    }
    return issues
  }

  /// Official Meta Threads Web Intent prefills text in the browser composer.
  static func shareURL(for composition: PlatformCompositionSnapshot) -> URL? {
    let text = composedText(for: composition)
    guard composition.platform == .threads, !text.isEmpty else { return nil }
    var components = URLComponents()
    components.scheme = "https"
    components.host = "www.threads.net"
    components.path = "/intent/post"
    components.queryItems = [URLQueryItem(name: "text", value: text)]
    components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return components.url
  }

  static func composedText(for composition: PlatformCompositionSnapshot) -> String {
    BrowserSharePlan.composedText(for: composition, characterLimit: 500)
  }

  func publish(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot,
    idempotencyKey: String
  ) async throws -> PublishOutcome {
    guard account.publishingPermission.canDirectPublish else {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "Threads token expired.")
    }

    if account.isSimulated {
      let postID = "th_\(idempotencyKey.prefix(10))"
      let handle = account.handle.replacingOccurrences(of: "@", with: "")
      return PublishOutcome(
        state: .published,
        remotePostID: postID,
        remotePostURL: "https://www.threads.net/@\(handle)/post/\(postID)",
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
      return PublishOutcome(state: .processing, remotePostID: nil, remotePostURL: nil, errorMessage: "Threads container is still processing.")
    }
    return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.threads.net/post/\(remotePostID)", errorMessage: nil)
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    guard account.analyticsPermission.canCollectAnalytics else {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: "Threads insights unavailable.")
    }

    if account.isSimulated {
      let views = max(25, Int(hoursSincePublish * 140))
      return AnalyticsFetchOutcome(
        metrics: [
          .views: views,
          .likes: views / 18,
          .replies: views / 90,
          .reposts: views / 120,
          .quotes: views / 250,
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
