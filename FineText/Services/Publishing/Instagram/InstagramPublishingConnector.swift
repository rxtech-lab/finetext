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
      oauthAuthorizeURL: "https://www.facebook.com/v21.0/dialog/oauth",
      officialDocsURL: "https://www.postman.com/meta/instagram/collection/6yqw8pt/instagram-api",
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

    // Instagram Graph API requires a publicly fetchable HTTPS image_url / video_url (e.g. presigned S3 URL).
    return PublishOutcome(
      state: .rejected,
      remotePostID: nil,
      remotePostURL: nil,
      errorMessage: "Instagram Graph API requires uploading media to a presigned HTTPS S3 URL before calling /media. Export for manual upload or configure presigned media hosting."
    )
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    guard let remotePostID else {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "Instagram media container was not created.")
    }
    if account.isSimulated {
      return PublishOutcome(state: .published, remotePostID: remotePostID, remotePostURL: "https://www.instagram.com/p/\(remotePostID)/", errorMessage: nil)
    }

    let token = try await SocialOAuthService.validAccessToken(for: account)
    var comps = URLComponents(string: "https://graph.facebook.com/v21.0/\(remotePostID)")!
    comps.queryItems = [
      URLQueryItem(name: "fields", value: "id,permalink,status_code"),
      URLQueryItem(name: "access_token", value: token),
    ]
    let (data, resp) = try await URLSession.shared.data(from: comps.url!)
    guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
      return PublishOutcome(state: .needsVerification, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "Unable to verify Instagram post status.")
    }
    struct IGStatus: Decodable { let id: String; let permalink: String?; let status_code: String? }
    let decoded = try JSONDecoder().decode(IGStatus.self, from: data)
    if decoded.status_code == "IN_PROGRESS" {
      return PublishOutcome(state: .processing, remotePostID: remotePostID, remotePostURL: decoded.permalink, errorMessage: "Instagram media is still processing.")
    }
    if decoded.status_code == "ERROR" || decoded.status_code == "EXPIRED" {
      return PublishOutcome(state: .rejected, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "Instagram container failed (\(decoded.status_code ?? "ERROR")).")
    }
    return PublishOutcome(state: .published, remotePostID: decoded.id, remotePostURL: decoded.permalink ?? "https://www.instagram.com/p/\(decoded.id)/", errorMessage: nil)
  }

  func fetchAnalytics(remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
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

    let token: String
    do {
      token = try await SocialOAuthService.validAccessToken(for: account)
    } catch {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: error.localizedDescription)
    }

    var metrics: [MetricKey: Int?] = [:]

    // 1. Insights endpoint (views, reach, likes, comments, shares, saved)
    var insightsComps = URLComponents(string: "https://graph.facebook.com/v21.0/\(remotePostID)/insights")!
    insightsComps.queryItems = [
      URLQueryItem(name: "metric", value: "views,reach,likes,comments,shares,saved"),
      URLQueryItem(name: "access_token", value: token),
    ]
    let (data, resp) = try await URLSession.shared.data(from: insightsComps.url!)
    guard let http = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    if http.statusCode == 401 || http.statusCode == 403 {
      return AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .reconnectRequired, isProcessing: false, errorMessage: "Instagram insights authorization expired.")
    }

    if (200...299).contains(http.statusCode) {
      struct IGInsightsResp: Decodable {
        struct Entry: Decodable {
          struct Value: Decodable { let value: Int? }
          let name: String
          let values: [Value]?
        }
        let data: [Entry]
      }
      if let entries = try? JSONDecoder().decode(IGInsightsResp.self, from: data).data {
        for entry in entries {
          let val = entry.values?.first?.value
          switch entry.name {
          case "views": metrics[.views] = val
          case "reach": metrics[.reach] = val
          case "likes": metrics[.likes] = val
          case "comments": metrics[.comments] = val
          case "shares": metrics[.shares] = val
          case "saved": metrics[.saves] = val
          default: break
          }
        }
      }
    }

    // 2. Fallback to basic media fields if insights missed likes/comments
    if metrics[.likes] == nil || metrics[.comments] == nil {
      var basicComps = URLComponents(string: "https://graph.facebook.com/v21.0/\(remotePostID)")!
      basicComps.queryItems = [
        URLQueryItem(name: "fields", value: "like_count,comments_count"),
        URLQueryItem(name: "access_token", value: token),
      ]
      if let (basicData, basicResp) = try? await URLSession.shared.data(from: basicComps.url!),
         let basicHTTP = basicResp as? HTTPURLResponse, (200...299).contains(basicHTTP.statusCode) {
        struct BasicIG: Decodable { let like_count: Int?; let comments_count: Int? }
        if let basic = try? JSONDecoder().decode(BasicIG.self, from: basicData) {
          if metrics[.likes] == nil { metrics[.likes] = basic.like_count }
          if metrics[.comments] == nil { metrics[.comments] = basic.comments_count }
        }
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
