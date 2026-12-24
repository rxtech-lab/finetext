import Foundation

/// LinkedIn Posts API connector with independent member/organization analytics qualification.
struct LinkedInPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .linkedin
  static let apiVersion = "202611"
  var send: LinkedInMediaUpload.Send = { try await URLSession.shared.data(for: $0) }
  var accessToken: @Sendable (PublishingAccountSnapshot) async throws -> String = {
    try await SocialOAuthService.validAccessToken(for: $0)
  }

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .linkedin,
      supportedMediaKinds: [.image, .video, .renderedVideo],
      requiresCompanionBackend: true,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Share in your browser without connecting LinkedIn. Direct publishing and post statistics require separate LinkedIn API permissions (via companion broker).",
      oauthAuthorizeURL: "https://www.linkedin.com/oauth/v2/authorization",
      officialDocsURL: "https://learn.microsoft.com/en-us/linkedin/marketing/community-management/shares/posts-api",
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

    let token: String
    do {
      token = try await accessToken(account)
    } catch {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: error.localizedDescription)
    }

    guard !account.remoteAccountID.isEmpty else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "Missing LinkedIn author URN. Reconnect LinkedIn.")
    }

    let visibility = composition.visibility == .publicPost ? "PUBLIC" : "CONNECTIONS"
    var payload: [String: Any] = [
      "author": account.remoteAccountID,
      "commentary": Self.composedText(for: composition),
      "visibility": visibility,
      "distribution": [
        "feedDistribution": "MAIN_FEED",
        "targetEntities": [],
        "thirdPartyDistributionChannels": [],
      ],
      "lifecycleState": "PUBLISHED",
      "isReshareDisabledByAuthor": false,
    ]

    let client = LinkedInMediaUpload(owner: account.remoteAccountID, token: token, send: send)
    if !mediaAssets.isEmpty {
      let ordered = composition.mediaAssetIDs.compactMap { id in mediaAssets.first { $0.id == id } }
      do {
        payload["content"] = try await client.content(for: ordered)
      } catch {
        // No post request has been sent yet. Do not mark upload interruptions as ambiguous submissions.
        let failure = error as? LinkedInMediaUpload.Failure
        return PublishOutcome(
          state: failure?.authorizationExpired == true ? .authorizationExpired : .rejected,
          remotePostID: nil, remotePostURL: nil,
          errorMessage: failure?.message ?? "LinkedIn media upload did not complete. No post was created. Try again."
        )
      }
    }

    let req = try client.request("posts", json: payload)
    let (data, resp) = try await send(req)
    guard let http = resp as? HTTPURLResponse else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Invalid response from LinkedIn API.")
    }
    if http.statusCode == 401 || http.statusCode == 403 {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "LinkedIn authorization expired or missing w_member_social scope.")
    }
    guard (200...299).contains(http.statusCode) else {
      let bodyText = String(data: data.prefix(300), encoding: .utf8) ?? ""
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "LinkedIn rejected post (HTTP \(http.statusCode)): \(bodyText)")
    }

    guard let postURN = http.value(forHTTPHeaderField: "x-restli-id")?.trimmed, !postURN.isEmpty else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil,
                            errorMessage: "LinkedIn accepted the request without returning a post ID. Check LinkedIn before retrying.")
    }
    return PublishOutcome(
      state: .published,
      remotePostID: postURN,
      remotePostURL: "https://www.linkedin.com/feed/update/\(postURN)/",
      errorMessage: nil
    )
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    guard let remotePostID else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Confirm post presence on LinkedIn before resubmitting.")
    }
    if account.isSimulated {
      return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.linkedin.com/feed/update/\(remotePostID)/", errorMessage: nil)
    }

    let token = try await SocialOAuthService.validAccessToken(for: account)
    let encodedURN = remotePostID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? remotePostID
    var req = URLRequest(url: URL(string: "https://api.linkedin.com/rest/posts/\(encodedURN)")!)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue(Self.apiVersion, forHTTPHeaderField: "LinkedIn-Version")
    req.setValue("2.0.0", forHTTPHeaderField: "X-Restli-Protocol-Version")

    let (_, resp) = try await URLSession.shared.data(for: req)
    if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
      return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.linkedin.com/feed/update/\(remotePostID)/", errorMessage: nil)
    }
    return PublishOutcome(state: .needsVerification, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "Confirm post presence on LinkedIn.")
  }

  func fetchAnalytics(remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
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

    let token: String
    do {
      token = try await SocialOAuthService.validAccessToken(for: account)
    } catch {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: error.localizedDescription)
    }

    let encodedURN = remotePostID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? remotePostID
    let queryTypes: [(MetricKey, String)] = [
      (.impressions, "IMPRESSION"),
      (.reactions, "REACTION"),
      (.comments, "COMMENT"),
      (.reposts, "RESHARE"),
    ]

    var metrics: [MetricKey: Int?] = [:]
    for (key, queryType) in queryTypes {
      let urlStr = "https://api.linkedin.com/rest/memberCreatorPostAnalytics?q=entity&entity=(share:\(encodedURN))&queryType=\(queryType)"
      guard let url = URL(string: urlStr) else { continue }
      var req = URLRequest(url: url)
      req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      req.setValue(Self.apiVersion, forHTTPHeaderField: "LinkedIn-Version")
      req.setValue("2.0.0", forHTTPHeaderField: "X-Restli-Protocol-Version")

      let (data, resp) = try await URLSession.shared.data(for: req)
      guard let http = resp as? HTTPURLResponse else { continue }
      if http.statusCode == 401 || http.statusCode == 403 {
        return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: "LinkedIn Community Management API analytics scope not authorized.")
      }
      if (200...299).contains(http.statusCode) {
        struct LIAnalyticsResp: Decodable {
          struct Element: Decodable { let count: Int? }
          let elements: [Element]?
        }
        metrics[key] = (try? JSONDecoder().decode(LIAnalyticsResp.self, from: data))?.elements?.first?.count
      }
    }

    return AnalyticsFetchOutcome(
      metrics: metrics,
      periodKind: .cumulative,
      remoteStatus: .live,
      analyticsState: .active,
      isProcessing: false,
      errorMessage: nil
    )
  }
}
