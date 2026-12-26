import CryptoKit
import Foundation

/// Medium OAuth publishing connector with browser handoff fallback and opt-in RapidAPI medium2 public stats.
struct MediumPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .medium
  static let newStoryURL = URL(string: "https://medium.com/new-story")!
  static let statsURL = URL(string: "https://medium.com/me/stats")!
  static let maxTags = 5
  static let maxTagLength = 25

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .medium,
      supportedMediaKinds: [],
      requiresCompanionBackend: true,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Publish Markdown stories directly via Medium OAuth or share in your browser. Log Views, Reads, Claps, and Responses free in Published, or opt in to automatic public Claps and Responses updates.",
      nativeMetrics: MetricKey.nativeKeys(for: .medium)
    )
  }

  func validate(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot?
  ) -> [CompositionValidationIssue] {
    var issues: [CompositionValidationIssue] = []

    if let account, !account.publishingPermission.canDirectPublish {
      issues.append(.init(
        severity: .blocker,
        code: "auth",
        message: "Medium publishing permission missing.",
        suggestedAction: "Reconnect Medium"
      ))
    }

    if composition.title.trimmed.isEmpty && composition.caption.trimmed.isEmpty {
      issues.append(.init(
        severity: .blocker,
        code: "empty",
        message: "Add a title or Markdown body for your Medium story.",
        suggestedAction: "Add Story Copy"
      ))
    }

    if mediaAssets.contains(where: { $0.kind.isVideoCompatible }) {
      issues.append(.init(
        severity: .blocker,
        code: "video_unsupported",
        message: "Medium does not support video uploads. Remove video attachments before publishing.",
        suggestedAction: "Remove Video"
      ))
    } else if account != nil && !mediaAssets.isEmpty {
      issues.append(.init(
        severity: .blocker,
        code: "media_unsupported",
        message: "Medium direct publishing supports Markdown text and external HTTPS image links. Remove local attachments or share in your browser.",
        suggestedAction: "Remove Attachments"
      ))
    }

    let cleanedTags = Self.normalizedTags(from: composition.hashtags)
    if cleanedTags.count > Self.maxTags {
      issues.append(.init(
        severity: .warning,
        code: "tags_limit",
        message: "Medium allows up to 5 tags. Only the first 5 tags will be sent.",
        suggestedAction: "Trim Tags"
      ))
    }
    if cleanedTags.contains(where: { $0.count > Self.maxTagLength }) {
      issues.append(.init(
        severity: .warning,
        code: "tag_length",
        message: "Medium tags are limited to 25 characters and longer tags will be truncated.",
        suggestedAction: "Shorten Tags"
      ))
    }

    issues.append(.init(
      severity: .info,
      code: "medium_analytics",
      message: "Views and Reads are logged free in Published via Open Medium Stats. Public stories can also opt in to automatic Claps and Responses updates when enabled on the server.",
      suggestedAction: nil
    ))

    return issues
  }

  static func normalizedTags(from raw: [String]) -> [String] {
    raw.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespacesAndNewlines)) }
      .filter { !$0.isEmpty }
  }

  static func shareURL(for composition: PlatformCompositionSnapshot) -> URL? {
    guard composition.platform == .medium,
          !composition.title.trimmed.isEmpty || !composition.caption.trimmed.isEmpty else { return nil }
    return newStoryURL
  }

  static func composedText(for composition: PlatformCompositionSnapshot) -> String {
    let title = composition.title.trimmed
    let body = composition.caption.trimmingCharacters(in: .whitespacesAndNewlines)
    if title.isEmpty { return body }
    if body.isEmpty { return "# \(title)" }
    if body.hasPrefix("# ") { return body }
    return "# \(title)\n\n\(body)"
  }

  static func publishStatus(for visibility: PostVisibility) -> String {
    switch visibility {
    case .publicPost: "public"
    case .unlisted: "unlisted"
    case .privatePost, .followersOnly: "draft"
    }
  }

  func publish(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot,
    idempotencyKey: String
  ) async throws -> PublishOutcome {
    guard account.publishingPermission.canDirectPublish else {
      return PublishOutcome(
        state: .authorizationExpired,
        remotePostID: nil,
        remotePostURL: nil,
        errorMessage: "Medium authorization expired."
      )
    }

    if let issue = validate(composition: composition, mediaAssets: mediaAssets, account: account)
      .first(where: { $0.severity == .blocker }) {
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: issue.message)
    }

    if account.isSimulated {
      let digest = SHA256.hash(data: Data(idempotencyKey.utf8))
      let hex = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
      let handle = account.handle.hasPrefix("@") ? account.handle : "@\(account.handle)"
      let status = Self.publishStatus(for: composition.visibility)
      return PublishOutcome(
        state: .published,
        remotePostID: hex,
        remotePostURL: "https://medium.com/\(handle)/demo-story-\(hex)",
        errorMessage: nil,
        publishStatus: status
      )
    }

    return try await PostServer.publish(composition, mediaAssets: mediaAssets, account: account, key: idempotencyKey)
  }

  func checkStatus(
    attemptID: UUID,
    idempotencyKey: String,
    remotePostID: String?,
    account: PublishingAccountSnapshot
  ) async throws -> PublishOutcome {
    if !account.isSimulated {
      return try await PostServer.verify(idempotencyKey, remoteID: remotePostID, account: account)
    }
    guard let remotePostID, !remotePostID.trimmed.isEmpty else {
      return PublishOutcome(
        state: .needsVerification,
        remotePostID: nil,
        remotePostURL: nil,
        errorMessage: "Check your Medium profile or drafts before resubmitting."
      )
    }
    let handle = account.handle.hasPrefix("@") ? account.handle : "@\(account.handle)"
    return PublishOutcome(
      state: .published,
      remotePostID: remotePostID.lowercased(),
      remotePostURL: "https://medium.com/\(handle)/demo-story-\(remotePostID.lowercased())",
      errorMessage: nil
    )
  }

  func fetchAnalytics(
    postID: UUID,
    remotePostID: String,
    hoursSincePublish: Double,
    account: PublishingAccountSnapshot
  ) async throws -> AnalyticsFetchOutcome {
    if account.isSimulated {
      let claps = max(12, Int(hoursSincePublish * 4.5))
      let responses = max(1, claps / 24)
      return AnalyticsFetchOutcome(
        metrics: [
          .claps: claps,
          .comments: responses,
        ],
        periodKind: .cumulative,
        remoteStatus: .live,
        analyticsState: .active,
        isProcessing: false,
        errorMessage: nil,
        observationID: UUID()
      )
    }

    // Live Medium automatic analytics requires explicit verified-public receipt + consent via PostServer.observe.
    return AnalyticsFetchOutcome(
      metrics: [:],
      periodKind: .cumulative,
      remoteStatus: .live,
      analyticsState: .unavailable,
      isProcessing: false,
      errorMessage: "Automatic tracking requires a verified public Medium publication and explicit consent."
    )
  }
}
