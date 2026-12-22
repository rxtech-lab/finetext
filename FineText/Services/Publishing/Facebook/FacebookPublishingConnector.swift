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
      oauthAuthorizeURL: "https://www.facebook.com/v21.0/dialog/oauth",
      officialDocsURL: "https://developers.facebook.com/docs/pages-api/posts/",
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

    let token: String
    do {
      token = try await SocialOAuthService.validAccessToken(for: account)
    } catch {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: error.localizedDescription)
    }

    guard !account.remoteAccountID.isEmpty else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "Missing Facebook Page ID. Reconnect your managed Page.")
    }

    var comps = URLComponents(string: "https://graph.facebook.com/v21.0/\(account.remoteAccountID)/feed")!
    comps.queryItems = [
      URLQueryItem(name: "message", value: composition.caption.trimmed),
      URLQueryItem(name: "access_token", value: token),
    ]
    var req = URLRequest(url: comps.url!)
    req.httpMethod = "POST"

    let (data, resp) = try await URLSession.shared.data(for: req)
    guard let http = resp as? HTTPURLResponse else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Invalid response from Facebook Graph API.")
    }
    if http.statusCode == 401 || http.statusCode == 403 {
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "Facebook Page authorization expired.")
    }
    guard (200...299).contains(http.statusCode) else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "Facebook Graph API rejected the post (HTTP \(http.statusCode)).")
    }

    struct FBPostResp: Decodable { let id: String }
    let postID = try JSONDecoder().decode(FBPostResp.self, from: data).id
    return PublishOutcome(
      state: .published,
      remotePostID: postID,
      remotePostURL: "https://www.facebook.com/\(postID)",
      errorMessage: nil
    )
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    guard let remotePostID else {
      return PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Check Facebook Page feed to verify post status.")
    }
    if account.isSimulated {
      return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.facebook.com/permalink.php?story_fbid=\(remotePostID)", errorMessage: nil)
    }

    let token = try await SocialOAuthService.validAccessToken(for: account)
    var comps = URLComponents(string: "https://graph.facebook.com/v21.0/\(remotePostID)")!
    comps.queryItems = [
      URLQueryItem(name: "fields", value: "id,permalink_url"),
      URLQueryItem(name: "access_token", value: token),
    ]
    let (data, resp) = try await URLSession.shared.data(from: comps.url!)
    guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
      return PublishOutcome(state: .needsVerification, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "Unable to verify Facebook post.")
    }
    struct FBCheck: Decodable { let id: String; let permalink_url: String? }
    let decoded = try JSONDecoder().decode(FBCheck.self, from: data)
    return PublishOutcome(state: .published, remotePostID: decoded.id, remotePostURL: decoded.permalink_url ?? "https://www.facebook.com/\(decoded.id)", errorMessage: nil)
  }

  func fetchAnalytics(remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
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

    let token: String
    do {
      token = try await SocialOAuthService.validAccessToken(for: account)
    } catch {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: error.localizedDescription)
    }

    var comps = URLComponents(string: "https://graph.facebook.com/v21.0/\(remotePostID)")!
    comps.queryItems = [
      URLQueryItem(name: "fields", value: "reactions.summary(total_count),comments.summary(total_count),shares"),
      URLQueryItem(name: "access_token", value: token),
    ]
    let (data, resp) = try await URLSession.shared.data(from: comps.url!)
    guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    if http.statusCode == 401 || http.statusCode == 403 {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: "Facebook Page token expired.")
    }
    guard (200...299).contains(http.statusCode) else {
      throw SocialOAuthError.providerError("Facebook metrics HTTP \(http.statusCode)")
    }

    struct FBMetrics: Decodable {
      struct SummaryWrap: Decodable {
        struct Summary: Decodable { let total_count: Int? }
        let summary: Summary?
      }
      struct Shares: Decodable { let count: Int? }
      let reactions: SummaryWrap?
      let comments: SummaryWrap?
      let shares: Shares?
    }
    let decoded = try JSONDecoder().decode(FBMetrics.self, from: data)

    // Fetch unique reach via insights
    var reach: Int?
    var insightComps = URLComponents(string: "https://graph.facebook.com/v21.0/\(remotePostID)/insights")!
    insightComps.queryItems = [
      URLQueryItem(name: "metric", value: "post_impressions_unique"),
      URLQueryItem(name: "access_token", value: token),
    ]
    if let (insData, insResp) = try? await URLSession.shared.data(from: insightComps.url!),
       let insHTTP = insResp as? HTTPURLResponse, (200...299).contains(insHTTP.statusCode) {
      struct InsResp: Decodable {
        struct Entry: Decodable {
          struct Val: Decodable { let value: Int? }
          let values: [Val]?
        }
        let data: [Entry]
      }
      reach = (try? JSONDecoder().decode(InsResp.self, from: insData))?.data.first?.values?.first?.value
    }

    return AnalyticsFetchOutcome(
      metrics: [
        .reach: reach,
        .reactions: decoded.reactions?.summary?.total_count,
        .comments: decoded.comments?.summary?.total_count,
        .shares: decoded.shares?.count,
      ],
      periodKind: .cumulative,
      remoteStatus: .live,
      analyticsState: .active,
      isProcessing: false,
      errorMessage: nil
    )
  }
}
