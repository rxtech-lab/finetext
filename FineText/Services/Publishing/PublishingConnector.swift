import Foundation
import SwiftData

struct ConnectorCapabilities: Sendable {
  let platform: PublishingPlatform
  let supportedMediaKinds: Set<MediaAssetKind>
  let requiresCompanionBackend: Bool
  let requiresHostedMedia: Bool
  let isMetered: Bool
  let availabilityNote: String
  let nativeMetrics: [MetricKey]
}

struct PublishOutcome: Sendable, Decodable {
  let state: PublicationState
  let remotePostID: String?
  let remotePostURL: String?
  let errorMessage: String?
  var blogRevision: Int? = nil
  var publishStatus: String? = nil
}

/// Describes how a composition opens in the user's web browser without requiring an API connection.
struct BrowserSharePlan: Sendable, Equatable {
  let platform: PublishingPlatform
  let url: URL
  let composedText: String
  /// True when the destination URL itself prefills the post composer with `composedText`.
  let prefillsTextInURL: Bool
  /// True when FineText should copy `composedText` to the clipboard before opening `url`.
  let copiesTextToClipboard: Bool
  let helperNote: String
  let openedMessage: String

  static func composedText(for composition: PlatformCompositionSnapshot, characterLimit: Int? = nil) -> String {
    let base = composition.caption.trimmingCharacters(in: .whitespacesAndNewlines)
    let missingTags = composition.hashtags.filter { !base.localizedCaseInsensitiveContains($0) }
    guard !missingTags.isEmpty else { return base }
    let combined = base.isEmpty ? missingTags.joined(separator: " ") : "\(base)\n\n\(missingTags.joined(separator: " "))"
    if let limit = characterLimit, combined.count > limit {
      return base
    }
    return combined
  }

  static func browserURL(_ raw: String) -> URL? {
    guard let url = URL(string: raw.trimmed, encodingInvalidCharacters: false),
          url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
          url.user == nil, url.password == nil else { return nil }
    return url
  }

  static func make(for composition: PlatformCompositionSnapshot, hasMedia: Bool = false) -> BrowserSharePlan? {
    if let raw = composition.publishURL {
      guard let url = browserURL(raw) else { return nil }
      let text = composedText(for: composition)
      if composition.platform == .custom, let limit = composition.captionLimit, text.count > limit { return nil }
      return BrowserSharePlan(
        platform: composition.platform, url: url, composedText: text,
        prefillsTextInURL: false, copiesTextToClipboard: !text.isEmpty,
        helperNote: "Copy the caption and open \(url.absoluteString) to finish posting in your browser.",
        openedMessage: text.isEmpty ? "Opened the publishing page" : "Caption copied. Paste it into the publishing page."
      )
    }
    switch composition.platform {
    case .x:
      let text = XPublishingConnector.composedText(for: composition)
      guard let url = XPublishingConnector.shareURL(for: composition) else { return nil }
      if url == XPublishingConnector.composerURL {
        return BrowserSharePlan(
          platform: .x, url: url, composedText: text,
          prefillsTextInURL: false, copiesTextToClipboard: true,
          helperNote: "This caption is too long for a share link. FineText will copy it and open X. Paste with ⌘V before adding media.",
          openedMessage: "Caption copied. Press ⌘V to paste it into X."
        )
      }
      return BrowserSharePlan(
        platform: .x,
        url: url,
        composedText: text,
        prefillsTextInURL: true,
        copiesTextToClipboard: false,
        helperNote: "Share to X opens your caption in the browser. Right-click any media to copy and paste it into X.",
        openedMessage: "Finish posting on X in your browser"
      )
    case .threads:
      let text = ThreadsPublishingConnector.composedText(for: composition)
      guard let url = ThreadsPublishingConnector.shareURL(for: composition) else { return nil }
      return BrowserSharePlan(
        platform: .threads,
        url: url,
        composedText: text,
        prefillsTextInURL: true,
        copiesTextToClipboard: false,
        helperNote: "Share to Threads opens your caption in the browser via Threads Web Intents. Right-click any media to copy and paste it into Threads.",
        openedMessage: "Finish posting on Threads in your browser"
      )
    case .linkedin:
      let text = LinkedInPublishingConnector.composedText(for: composition)
      guard let url = LinkedInPublishingConnector.shareURL(for: composition) else { return nil }
      return BrowserSharePlan(
        platform: .linkedin,
        url: url,
        composedText: text,
        prefillsTextInURL: true,
        copiesTextToClipboard: true,
        helperNote: "Share to LinkedIn opens the post composer in your browser with your caption (and copies it to your clipboard as backup). Right-click any media to copy and paste it into LinkedIn.",
        openedMessage: "Opened LinkedIn composer (caption copied as backup)"
      )
    case .facebook:
      let text = FacebookPublishingConnector.composedText(for: composition)
      guard let url = FacebookPublishingConnector.shareURL(for: composition, hasMedia: hasMedia) else { return nil }
      return BrowserSharePlan(
        platform: .facebook,
        url: url,
        composedText: text,
        prefillsTextInURL: false,
        copiesTextToClipboard: !text.isEmpty,
        helperNote: "Facebook doesn’t support prefilling post text via URL. Share to Facebook copies your caption and opens Facebook in your browser so you can paste and post. Right-click any media to copy and paste it.",
        openedMessage: text.isEmpty ? "Opened Facebook in your browser" : "Caption copied — paste and finish posting on Facebook"
      )
    case .instagram:
      let text = InstagramPublishingConnector.composedText(for: composition)
      guard let url = InstagramPublishingConnector.shareURL(for: composition, hasMedia: hasMedia) else { return nil }
      return BrowserSharePlan(
        platform: .instagram,
        url: url,
        composedText: text,
        prefillsTextInURL: false,
        copiesTextToClipboard: !text.isEmpty,
        helperNote: "Instagram doesn’t support prefilling captions via URL. Share to Instagram copies your caption and opens Instagram in your browser — click Create, add your media, and paste.",
        openedMessage: text.isEmpty ? "Opened Instagram in your browser" : "Caption copied — click Create on Instagram and paste"
      )
    case .medium:
      let text = MediumPublishingConnector.composedText(for: composition)
      guard let url = MediumPublishingConnector.shareURL(for: composition) else { return nil }
      return BrowserSharePlan(
        platform: .medium,
        url: url,
        composedText: text,
        prefillsTextInURL: false,
        copiesTextToClipboard: !text.isEmpty,
        helperNote: "Share to Medium copies your Markdown story and opens Medium’s story editor in your browser so you can paste and publish.",
        openedMessage: "Markdown copied — paste into Medium’s editor to finish publishing"
      )
    case .flowcyBlog, .youtube, .tiktok, .gmail, .outlook, .custom:
      return nil
    }
  }
}

/// A public permalink and the identifier used by the platform's analytics API can differ.
struct PublishedLink {
  let url: URL
  let platform: PublishingPlatform
  let remoteID: String?

  static func postsByDraft(_ posts: [PlatformComposition]) -> [UUID: [PlatformComposition]] {
    Dictionary(grouping: posts.filter { !$0.platform.isEmail }, by: \.draftID)
  }

  init?(_ raw: String, platform: PublishingPlatform, apiID: String = "") {
    guard let url = BrowserSharePlan.browserURL(raw), !platform.isEmail,
          let host = url.host?.lowercased(), !url.path.isEmpty, url.path != "/" else { return nil }
    let parts = url.path.split(separator: "/").map(String.init)
    func after(_ component: String) -> String? {
      guard let i = parts.firstIndex(of: component), i + 1 < parts.count else { return nil }
      return parts[i + 1]
    }
    func query(_ key: String) -> String? {
      URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == key }?.value
    }
    func matches(_ domains: String...) -> Bool {
      domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    let candidate: String?
    let pattern: String
    switch platform {
    case .x:
      guard matches("x.com", "twitter.com"), let status = after("status") else { return nil }
      candidate = status
      pattern = "^[0-9]+$"
    case .youtube:
      guard matches("youtube.com", "youtu.be") else { return nil }
      candidate = matches("youtu.be") ? parts.first : (query("v") ?? after("shorts") ?? after("live"))
      guard candidate != nil else { return nil }
      pattern = "^[a-zA-Z0-9_-]+$"
    case .tiktok:
      guard matches("tiktok.com") else { return nil }
      candidate = after("video") ?? after("photo")
      pattern = "^[0-9]+$"
    case .linkedin:
      guard matches("linkedin.com"), parts != ["feed"] else { return nil }
      candidate = after("update")
      pattern = "^urn:li:(share|ugcPost|activity):[0-9]+$"
    case .facebook:
      guard matches("facebook.com", "fb.watch") else { return nil }
      candidate = query("story_fbid") ?? after("posts") ?? (parts.count == 1 && url.path.contains("_") ? parts.first : nil)
      pattern = "^[0-9]+(_[0-9]+)?$"
    case .instagram, .threads:
      if platform == .instagram {
        guard matches("instagram.com"), ["p", "reel", "reels", "tv", "share"].contains(where: { after($0) != nil }) else {
          return nil
        }
      } else {
        guard matches("threads.net", "threads.com"), after("post") != nil || after("t") != nil else { return nil }
      }
      // Public shortcodes aren't Graph API media IDs.
      candidate = nil
      pattern = "^[0-9]+$"
    case .medium:
      guard case .valid(let id) = Self.parseMediumLink(url: url, host: host, parts: parts, apiID: apiID) else { return nil }
      self.url = url
      self.platform = .medium
      self.remoteID = id
      return
    case .flowcyBlog:
      guard matches("flowcy.dev"), after("blog") != nil else { return nil }
      candidate = nil
      pattern = "^[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$"
    case .custom:
      candidate = nil
      pattern = "^$"
    case .gmail, .outlook:
      return nil
    }
    let id = apiID.trimmed.isEmpty ? candidate : apiID.trimmed
    remoteID = id.flatMap { $0.range(of: pattern, options: .regularExpression) != nil ? $0 : nil }
    if platform == .x || platform == .youtube || !apiID.trimmed.isEmpty {
      guard remoteID != nil else { return nil }
    }
    self.url = url
    self.platform = platform
  }

  private enum MediumLinkParse {
    case invalid
    case valid(String?)
  }

  /// Extracts a normalized lowercase Medium hex story ID across medium.com, subdomains, and custom domains.
  /// Rejects draft editor URLs (/edit) and non-story routes (/@user, /me/..., /tag/..., /new-story).
  /// Returns `.invalid` for rejected URLs; returns `.valid(nil)` for valid custom-domain links without a hex story ID.
  private static func parseMediumLink(url: URL, host: String, parts: [String], apiID: String) -> MediumLinkParse {
    let lowerParts = parts.map { $0.lowercased() }
    guard !parts.isEmpty else { return .invalid }
    if lowerParts.last == "edit" { return .invalid }

    let isMediumHost = host == "medium.com" || host.hasSuffix(".medium.com")
    if isMediumHost {
      let blockedRoots: Set<String> = ["me", "tag", "new-story", "m", "plans", "membership", "search", "about"]
      if let first = lowerParts.first, blockedRoots.contains(first) { return .invalid }
      if parts.count == 1 && (host == "medium.com" || parts[0].hasPrefix("@")) { return .invalid }
    }

    let explicit = apiID.trimmed
    if !explicit.isEmpty {
      guard explicit.range(of: "^[0-9a-fA-F]{8,16}$", options: .regularExpression) != nil else { return .invalid }
      return .valid(explicit.lowercased())
    }

    let hexPattern = "^[0-9a-fA-F]{8,16}$"
    var extracted: String?
    if parts.count >= 2 && lowerParts[0] == "p" {
      let token = parts[1]
      if token.range(of: hexPattern, options: .regularExpression) != nil {
        extracted = token.lowercased()
      } else {
        return .invalid
      }
    } else if let last = parts.last {
      if last.range(of: hexPattern, options: .regularExpression) != nil {
        extracted = last.lowercased()
      } else if let dashIndex = last.lastIndex(of: "-") {
        let suffix = String(last[last.index(after: dashIndex)...])
        if suffix.range(of: hexPattern, options: .regularExpression) != nil {
          extracted = suffix.lowercased()
        }
      }
    }

    if isMediumHost && extracted == nil { return .invalid }
    return .valid(extracted)
  }
}

enum PublishedLinkError: LocalizedError {
  case duplicate, invalidAccount, invalidCount, invalidSource

  var errorDescription: String? {
    switch self {
    case .duplicate: "This post is already in Published."
    case .invalidAccount: "Choose an account with analytics access and enter a valid post ID."
    case .invalidCount: "Enter a whole number of zero or more for this post."
    case .invalidSource: "Choose a matching Composer post and a publication date in the past."
    }
  }
}

struct AnalyticsFetchOutcome: Sendable {
  let metrics: [MetricKey: Int?]
  let periodKind: MetricPeriodKind
  let remoteStatus: RemotePostStatus
  let analyticsState: PostAnalyticsState
  let isProcessing: Bool
  let errorMessage: String?
  var capturedAt: Date? = nil
  var observationID: UUID? = nil
}

enum PublishingError: LocalizedError, Sendable {
  case temporaryStorageBlocksPublishing
  case missingAccount
  case validationBlocked([CompositionValidationIssue])
  case permissionRequired(String)
  case ambiguousAttemptRequiresVerification
  case retryBlockedUntilReauthorized

  var errorDescription: String? {
    switch self {
    case .temporaryStorageBlocksPublishing:
      return "Direct publishing is paused during a temporary session because FineText cannot reliably persist publication receipts."
    case .missingAccount:
      return "Select a connected account before publishing."
    case .validationBlocked(let issues):
      return issues.map(\.message).joined(separator: " ")
    case .permissionRequired(let message):
      return message
    case .ambiguousAttemptRequiresVerification:
      return "Previous submission acceptance is uncertain. Check remote status or verify manually before submitting again to prevent duplicates."
    case .retryBlockedUntilReauthorized:
      return "Reconnect the expired account and confirm the previous attempt failed before retrying."
    }
  }
}

/// Official publishing and analytics connector contract implemented independently per platform.
protocol PublishingConnector: Sendable {
  var platform: PublishingPlatform { get }
  var capabilities: ConnectorCapabilities { get }

  func validate(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot?
  ) -> [CompositionValidationIssue]

  func publish(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot,
    idempotencyKey: String
  ) async throws -> PublishOutcome

  func checkStatus(
    attemptID: UUID,
    idempotencyKey: String,
    remotePostID: String?,
    account: PublishingAccountSnapshot
  ) async throws -> PublishOutcome

  func fetchAnalytics(
    postID: UUID,
    remotePostID: String,
    hoursSincePublish: Double,
    account: PublishingAccountSnapshot
  ) async throws -> AnalyticsFetchOutcome
}

/// Sendable snapshots so connectors stay strictly Swift 6 concurrency safe off the main actor.
struct PlatformCompositionSnapshot: Sendable {
  let id: UUID
  let platform: PublishingPlatform
  let publishURL: String?
  let title: String
  let caption: String
  let blog: BlogDocument?
  let captionLimit: Int?
  let descriptionText: String
  let hashtags: [String]
  let visibility: PostVisibility
  let contentHash: String
  let mediaAssetIDs: [UUID]
  let unresolvedClaimCount: Int

  @MainActor init(_ model: PlatformComposition) {
    self.id = model.id
    self.platform = model.platform
    self.publishURL = model.publishURL
    self.title = model.title
    self.caption = model.outputCaption
    if model.platform == .flowcyBlog {
      var document = model.blogDocument
      document.translations[0].markdown = model.outputCaption
      self.blog = document
    } else { self.blog = nil }
    self.captionLimit = model.captionLimit
    self.descriptionText = model.outputDescription
    self.hashtags = model.hashtags
    self.visibility = model.visibility
    self.contentHash = model.contentHash
    self.mediaAssetIDs = model.mediaAssetIDs
    self.unresolvedClaimCount = model.unresolvedClaimCount
  }
}

struct MediaAssetSnapshot: Sendable {
  let id: UUID
  let kind: MediaAssetKind
  let title: String
  let relativeFilePath: String
  let mimeType: String
  let durationSeconds: Double?

  let localFileURL: URL

  @MainActor init(_ model: MediaAsset, directory: URL = ManagedMediaStore.defaultDirectory) {
    self.localFileURL = model.localURL(in: directory)
    self.id = model.id
    self.kind = model.kind
    self.title = model.title
    self.relativeFilePath = model.relativeFilePath
    self.mimeType = model.mimeType
    self.durationSeconds = model.durationSeconds
  }
}

struct PublishingAccountSnapshot: Sendable {
  let id: UUID
  let platform: PublishingPlatform
  let handle: String
  let displayName: String
  let accountKind: String
  let remoteAccountID: String
  let grantedScopes: [String]
  let publishingPermission: AccountPublishingPermission
  let analyticsPermission: AccountAnalyticsPermission
  let isSimulated: Bool

  @MainActor init(_ model: PublishingAccount) {
    self.id = model.id
    self.platform = model.platform
    self.handle = model.handle
    self.displayName = model.displayName
    self.accountKind = model.accountKind
    self.remoteAccountID = model.remoteAccountID
    self.grantedScopes = model.grantedScopes
    self.publishingPermission = model.publishingPermission
    self.analyticsPermission = model.analyticsPermission
    self.isSimulated = model.isSimulated
  }
}

/// Direct publishing and email connectors.
struct PublishingConnectorRegistry: Sendable {
  let connectors: [PublishingPlatform: any PublishingConnector]

  static let live = PublishingConnectorRegistry(connectors: [
    .flowcyBlog: BlogConnector(),
    .x: XPublishingConnector(),
    .threads: ThreadsPublishingConnector(),
    .instagram: InstagramPublishingConnector(),
    .facebook: FacebookPublishingConnector(),
    .linkedin: LinkedInPublishingConnector(),
    .youtube: YouTubePublishingConnector(),
    .tiktok: TikTokPublishingConnector(),
    .medium: MediumPublishingConnector(),
    .gmail: GmailPublishingConnector(),
    .outlook: OutlookPublishingConnector(),
  ])

  func connector(for platform: PublishingPlatform) -> (any PublishingConnector)? {
    connectors[platform]
  }
}

/// Coordinates durable pre-submission persistence, batch publishing, retry safety, status checks, and export fallback.
@MainActor final class PublishingService {
  private let context: ModelContext
  let registry: PublishingConnectorRegistry
  private let mediaDirectory: URL

  init(
    context: ModelContext,
    registry: PublishingConnectorRegistry = .live,
    mediaDirectory: URL = ManagedMediaStore.defaultDirectory
  ) {
    self.context = context
    self.registry = registry
    self.mediaDirectory = mediaDirectory
  }

  func validate(
    composition: PlatformComposition,
    mediaAssets: [MediaAsset],
    account: PublishingAccount?,
    forBrowserShare: Bool = false
  ) -> [CompositionValidationIssue] {
    if mediaAssets.contains(where: \.isLiveMotion) {
      return [.init(severity: .blocker, code: "liveMotion", message: "Render the motion video before publishing.", suggestedAction: "Choose Media")]
    }
    if composition.publishURL != nil || composition.platform == .custom {
      if composition.platform == .custom && account != nil {
        return [.init(severity: .blocker, code: "manual", message: "Custom platforms use manual posting.", suggestedAction: "Review in Composer")]
      }
      guard account == nil, composition.isManual || (forBrowserShare && BrowserSharePlan.browserURL(composition.publishURL ?? "") != nil) else {
        return [.init(severity: .blocker, code: "browser", message: "This destination uses a custom browser URL.", suggestedAction: "Review in Composer")]
      }
      var issues: [CompositionValidationIssue] = []
      if let limit = composition.captionLimit, BrowserSharePlan.composedText(for: PlatformCompositionSnapshot(composition)).count > limit {
        issues.append(.init(severity: .blocker, code: "length", message: "Shorten the post to \(limit) characters, including hashtags.", suggestedAction: "Shorten caption"))
      }
      if composition.outputCaption.trimmed.isEmpty && mediaAssets.isEmpty {
        issues.append(.init(severity: .blocker, code: "empty", message: "Add a caption or media.", suggestedAction: "Add content"))
      }
      if composition.unresolvedClaimCount > 0 {
        issues.append(.init(severity: .warning, code: "claims", message: "Review unverified claims before posting.", suggestedAction: "Review claims"))
      }
      return issues
    }
    let allowBrowserWithoutAccount = composition.platform == .x || (forBrowserShare && composition.platform.supportsBrowserShare)
    if account == nil && !allowBrowserWithoutAccount {
      return [.init(severity: .blocker, code: "account", message: "Choose a connected account for this post.", suggestedAction: "Choose account")]
    }
    if let account, account.platform != composition.platform {
      return [.init(severity: .blocker, code: "account", message: "The account belongs to another platform.", suggestedAction: "Choose account")]
    }
    guard let connector = registry.connector(for: composition.platform) else {
      return [.init(severity: .blocker, code: "connector", message: "Direct publishing is unavailable.", suggestedAction: "Export the post")]
    }
    return connector.validate(
      composition: PlatformCompositionSnapshot(composition),
      mediaAssets: mediaAssets.map { MediaAssetSnapshot($0, directory: mediaDirectory) },
      account: account.map(PublishingAccountSnapshot.init)
    )
  }

  /// Publishes a single composition with durable pre-submission persistence and duplicate-submission protection.
  func publish(
    composition: PlatformComposition,
    mediaAssets: [MediaAsset],
    account: PublishingAccount,
    workflowName: String,
    workflowVersionNumber: Int,
    storageHealth: StorageHealth,
    confirmedManualResubmissionAfterAmbiguity: Bool = false
  ) async throws -> (attempt: PublicationAttempt, post: PublishedPost?) {
    guard storageHealth.isPersistent else {
      throw PublishingError.temporaryStorageBlocksPublishing
    }

    guard composition.accountID == nil || composition.accountID == account.id else {
      throw PublishingError.missingAccount
    }
    let issues = validate(composition: composition, mediaAssets: mediaAssets, account: account)
    let blockers = issues.filter { $0.severity == .blocker }
    guard blockers.isEmpty else {
      throw PublishingError.validationBlocked(blockers)
    }

    guard let connector = registry.connector(for: composition.platform) else { throw PublishingError.missingAccount }
    // Check existing attempts for this composition to enforce duplicate prevention & re-auth guard.
    let existingAttempts = fetchAttempts(for: composition.id)
    if let latest = existingAttempts.first(where: { $0.accountID == account.id }) {
      if [.uploading, .processing].contains(latest.state) { throw PublishingError.ambiguousAttemptRequiresVerification }
      if latest.state == .needsVerification && !confirmedManualResubmissionAfterAmbiguity {
        throw PublishingError.ambiguousAttemptRequiresVerification
      }
      if latest.state == .authorizationExpired {
        guard account.publishingPermission.canDirectPublish else {
          throw PublishingError.retryBlockedUntilReauthorized
        }
        // Only allow retry once previous attempt is explicitly confirmed unsuccessful.
        throw PublishingError.retryBlockedUntilReauthorized
      }
      if latest.state == .published && latest.approvedContentHash == composition.contentHash {
        let existingPost = fetchPosts().first { $0.attemptID == latest.id }
        return (latest, existingPost)
      }
    }

    let contentHash = composition.contentHash
    composition.approvedContentHash = contentHash

    // 1. Persist attempt BEFORE calling any remote API.
    let attempt = PublicationAttempt(
      compositionID: composition.id,
      draftID: composition.draftID,
      platform: composition.platform,
      accountID: account.id,
      approvedContentHash: contentHash,
      selectedMediaIDs: composition.mediaAssetIDs
    )
    attempt.state = .uploading
    attempt.uploadProgress = 0.25
    context.insert(attempt)
    try context.save()

    let compSnap = PlatformCompositionSnapshot(composition)
    let mediaSnaps = mediaAssets.map { MediaAssetSnapshot($0, directory: mediaDirectory) }
    let accountSnap = PublishingAccountSnapshot(account)

    do {
      let outcome = try await connector.publish(
        composition: compSnap,
        mediaAssets: mediaSnaps,
        account: accountSnap,
        idempotencyKey: attempt.idempotencyKey
      )
      return finalize(
        attempt: attempt,
        outcome: outcome,
        composition: composition,
        mediaAssets: mediaAssets,
        account: account,
        workflowName: workflowName,
        workflowVersionNumber: workflowVersionNumber
      )
    } catch {
      // Unexpected network drop -> uncertain acceptance; NEVER auto-retry.
      attempt.state = .needsVerification
      attempt.errorMessage = "Connection interrupted before confirmation: \(error.localizedDescription). Check remote status before resubmitting."
      try? context.save()
      return (attempt, nil)
    }
  }

  /// Checks remote status of a `.processing`, `.needsVerification`, or `.authorizationExpired` attempt.
  func verifyAttempt(
    _ attempt: PublicationAttempt,
    composition: PlatformComposition,
    mediaAssets: [MediaAsset],
    account: PublishingAccount,
    workflowName: String,
    workflowVersionNumber: Int
  ) async throws -> PublishedPost? {
    guard attempt.accountID == account.id, attempt.platform == account.platform,
          attempt.compositionID == composition.id else { throw PublishingError.missingAccount }
    guard let connector = registry.connector(for: attempt.platform) else { throw PublishingError.missingAccount }
    if let saved = fetchPosts().first(where: { $0.attemptID == attempt.id }) { return saved }
    let outcome = try await connector.checkStatus(
      attemptID: attempt.id,
      idempotencyKey: attempt.idempotencyKey,
      remotePostID: attempt.remotePostID,
      account: PublishingAccountSnapshot(account)
    )
    if let saved = fetchPosts().first(where: { $0.attemptID == attempt.id }) { return saved }
    let (_, post) = finalize(
      attempt: attempt,
      outcome: outcome,
      composition: composition,
      mediaAssets: mediaAssets,
      account: account,
      workflowName: workflowName,
      workflowVersionNumber: workflowVersionNumber
    )
    return post
  }

  /// Retries ONLY a confirmed `.rejected` attempt.
  func retryRejectedAttempt(
    _ attempt: PublicationAttempt,
    composition: PlatformComposition,
    mediaAssets: [MediaAsset],
    account: PublishingAccount,
    workflowName: String,
    workflowVersionNumber: Int,
    storageHealth: StorageHealth
  ) async throws -> (attempt: PublicationAttempt, post: PublishedPost?) {
    guard attempt.accountID == account.id, attempt.platform == account.platform,
          attempt.compositionID == composition.id else { throw PublishingError.missingAccount }
    guard attempt.state == .rejected else {
      if attempt.state == .authorizationExpired {
        throw PublishingError.retryBlockedUntilReauthorized
      }
      throw PublishingError.ambiguousAttemptRequiresVerification
    }
    return try await publish(
      composition: composition,
      mediaAssets: mediaAssets,
      account: account,
      workflowName: workflowName,
      workflowVersionNumber: workflowVersionNumber,
      storageHealth: storageHealth
    )
  }

  /// Exports text + attached media files for manual publication WITHOUT marking the post as published.
  func exportForManualPublication(
    composition: PlatformComposition,
    mediaAssets: [MediaAsset],
    destinationFolder: URL
  ) throws -> URL {
    let variant = composition.rewriteStepID == nil && composition.destinationAlias == nil ? "" : "-\(composition.id.uuidString.prefix(8))"
    let exportDir = destinationFolder.appending(
      path: "FineText-\(composition.platform.displayName)\(variant)-\(Date.now.formatted(.iso8601.year().month().day()))",
      directoryHint: .isDirectory
    )
    try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

    let textContent = """
    Platform: \(composition.customPlatform?.name ?? composition.platform.displayName)
    Destination: \(composition.destinationName)
    Visibility: \(composition.visibility.displayName)
    \(composition.title.isEmpty ? "" : "Title: \(composition.title)\n")
    Caption:
    \(composition.outputCaption)
    \(composition.outputDescription.isEmpty ? "" : "\nDescription:\n\(composition.outputDescription)\n")
    \(composition.hashtags.isEmpty ? "" : "\nHashtags: \(composition.hashtags.joined(separator: " "))")
    """
    try textContent.write(to: exportDir.appending(path: "post.txt"), atomically: true, encoding: .utf8)

    for asset in mediaAssets {
      let source = asset.localURL(in: mediaDirectory)
      guard asset.fileExists(in: mediaDirectory) else { continue }
      for file in [source] + asset.captionFiles(in: mediaDirectory) {
        let dest = exportDir.appending(path: file.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: file, to: dest)
      }
    }
    return exportDir
  }

  /// Confirm this revision without submitting it again or changing its publishing account.
  func attachLivePostURL(
    _ link: PublishedLink,
    for composition: PlatformComposition,
    account: PublishingAccount?,
    workflowName: String,
    workflowVersionNumber: Int,
    publishedAt: Date = .now
  ) throws -> PublishedPost {
    guard publishedAt <= .now, composition.modelContext === context, !composition.isDeleted,
          composition.platform == link.platform, composition.publishURL?.trimmed != link.url.absoluteString else {
      throw PublishedLinkError.invalidSource
    }
    if let account {
      guard link.platform != .medium else { throw PublishedLinkError.invalidAccount }
      guard account.platform == link.platform, account.analyticsPermission.canCollectAnalytics,
            link.remoteID != nil else { throw PublishedLinkError.invalidAccount }
    }
    let existing = try StudioPersistence.posts(in: context, session: .current)
    guard !existing.contains(where: {
      $0.publishedURL == link.url.absoluteString ||
        ($0.platform == link.platform && link.remoteID != nil && $0.remotePostID == link.remoteID)
    }) else { throw PublishedLinkError.duplicate }

    let caption = composition.outputCaption
    let label = composition.title.trimmed
    let post = PublishedPost(
      draftID: composition.draftID,
      runID: composition.runID,
      compositionID: composition.id,
      platform: link.platform,
      accountID: account?.id,
      accountHandle: account?.handle ?? "Browser",
      workflowName: workflowName,
      workflowVersionNumber: workflowVersionNumber,
      translationTiming: TranslationTiming(rawValue: composition.translationTimingRaw) ?? .none,
      languageCode: composition.languageCode,
      mediaKindRaw: composition.mediaAssetIDs.isEmpty ? "text" : "media",
      title: label.isEmpty ? (caption.isEmpty ? link.url.absoluteString : String(caption.prefix(48))) : label,
      caption: caption,
      approvedContentHash: composition.contentHash,
      publishedURL: link.url.absoluteString,
      remotePostID: link.remoteID ?? "",
      publishedAt: publishedAt,
      analyticsState: account == nil ? .unavailable : .active
    )
    // Linking an older post to an account is a request to track it.
    if post.isTrackingPaused { post.trackingPausedByUser = false }
    try context.save()
    try context.transaction {
      context.insert(post)
      composition.approvedContentHash = post.approvedContentHash
      composition.isLockedAfterPublish = true
      composition.selectedForPublish = false
    }
    return post
  }

  func recordAudience(_ count: Int, for post: PublishedPost, capturedAt now: Date = .now,
                      entryID requestedID: UUID? = nil, correcting original: MetricSnapshot? = nil) throws {
    guard let metric = post.audienceMetric else { throw PublishedLinkError.invalidCount }
    try recordMetrics([metric: count], for: post, capturedAt: now, entryID: requestedID, correcting: original)
  }

  /// Records or edits a sparse multi-metric manual snapshot (e.g. Views, Reads, Claps, Responses on Medium).
  /// Blank metrics are omitted rather than stored as zero; explicit zeroes are preserved.
  func recordMetrics(_ metrics: [MetricKey: Int], for post: PublishedPost, capturedAt now: Date = .now,
                     entryID requestedID: UUID? = nil, observationID: UUID? = nil,
                     correcting original: MetricSnapshot? = nil) throws {
    let entryID = requestedID ?? original?.manualEntryID ?? UUID()
    let allowed: Set<MetricKey> = post.platform == .medium
      ? Set(MetricKey.nativeKeys(for: .medium))
      : Set([post.audienceMetric].compactMap(\.self))
    guard !metrics.isEmpty,
          post.modelContext === context, !post.isDeleted,
          metrics.allSatisfy({ allowed.contains($0.key) && PublishedPost.audienceRange.contains($0.value) }) else {
      throw PublishedLinkError.invalidCount
    }
    let raw = Dictionary(uniqueKeysWithValues: metrics.map { ($0.key.rawValue, Optional($0.value)) })
    if let snapshot = original ?? post.snapshots.first(where: { $0.manualEntryID == entryID }) {
      guard snapshot.manualEntryID == nil || snapshot.manualEntryID == entryID,
            post.canEditCount(snapshot), post.snapshots.contains(where: { $0 === snapshot }),
            !snapshot.isDeleted else { throw PublishedLinkError.invalidCount }
      try context.save()
      try context.transaction {
        snapshot.rawMetrics = raw
        snapshot.manualEntryID = entryID
      }
      return
    }
    let snapshot = MetricSnapshot(
      id: observationID ?? entryID,
      postID: post.id,
      capturedAt: now,
      hoursSincePublish: max(0, now.timeIntervalSince(post.publishedAt) / 3600),
      metrics: Dictionary(uniqueKeysWithValues: metrics.map { ($0.key, Optional($0.value)) })
    )
    snapshot.manualEntryID = entryID
    try context.save()
    try context.transaction { post.snapshots.append(snapshot) }
  }

  /// Restores a server-verified public Medium publication receipt onto a browser-linked story.
  func restoreMediumReceipt(
    publicationKey: String,
    account: PublishingAccount,
    remoteID: String,
    publishStatus: String,
    for post: PublishedPost
  ) throws {
    guard post.platform == .medium, account.platform == .medium,
          post.modelContext === context, !post.isDeleted,
          publishStatus == "public", !publicationKey.trimmed.isEmpty,
          remoteID.range(of: "^[0-9a-fA-F]{8,16}$", options: .regularExpression) != nil else {
      throw PublishedLinkError.invalidAccount
    }
    try context.save()
    try context.transaction {
      post.accountID = account.id
      post.accountHandle = account.handle
      post.remotePostID = remoteID.lowercased()
      post.trackingPausedByUser = true
      post.analyticsState = .unavailable
      post.mediumMetadata = PublishedPost.MediumMetadata(
        publicationKey: publicationKey,
        publishStatus: publishStatus,
        delayedNotice: nil
      )
    }
  }

  private func finalize(
    attempt: PublicationAttempt,
    outcome: PublishOutcome,
    composition: PlatformComposition,
    mediaAssets: [MediaAsset],
    account: PublishingAccount,
    workflowName: String,
    workflowVersionNumber: Int
  ) -> (PublicationAttempt, PublishedPost?) {
    attempt.state = outcome.state
    attempt.remotePostID = outcome.remotePostID ?? attempt.remotePostID
    attempt.remotePostURL = outcome.remotePostURL ?? attempt.remotePostURL
    attempt.errorMessage = outcome.errorMessage
    attempt.uploadProgress = outcome.state == .published ? 1.0 : attempt.uploadProgress

    if outcome.state == .authorizationExpired {
      account.publishingPermission = .expired
    }

    var createdPost: PublishedPost?
    if outcome.state == .published, let remoteID = attempt.remotePostID {
      // Lock approved composition revision
      composition.isLockedAfterPublish = true
      composition.approvedContentHash = attempt.approvedContentHash

      let mediaKind = mediaAssets.first?.kind.rawValue ?? "text"
      let post = PublishedPost(
        draftID: composition.draftID,
        runID: composition.runID,
        compositionID: composition.id,
        attemptID: attempt.id,
        platform: composition.platform,
        accountID: account.id,
        accountHandle: account.handle,
        workflowName: workflowName,
        workflowVersionNumber: workflowVersionNumber,
        translationTiming: TranslationTiming(rawValue: composition.translationTimingRaw) ?? .none,
        languageCode: composition.languageCode,
        mediaKindRaw: mediaKind,
        title: composition.title.isEmpty ? String(composition.caption.prefix(52)) : composition.title,
        caption: composition.outputCaption,
        approvedContentHash: attempt.approvedContentHash,
        publishedURL: attempt.remotePostURL ?? "",
        remotePostID: remoteID,
        publishedAt: .now,
        analyticsState: account.analyticsPermission.canCollectAnalytics ? .active : .unavailable
      )
      if post.platform == .flowcyBlog {
        var document = composition.blogDocument
        document.id = UUID(uuidString: remoteID)
        document.revision = outcome.blogRevision
        document.publishedAt = Date.now.ISO8601Format()
        composition.blogData = try? JSONEncoder().encode(document)
        if let previous = fetchPosts().first(where: { $0.platform == .flowcyBlog && $0.remotePostID == remoteID }) {
          previous.title = post.title
          previous.caption = post.caption
          previous.publishedURL = post.publishedURL
          previous.attemptID = attempt.id
          previous.approvedContentHash = post.approvedContentHash
          previous.languageCode = post.languageCode
          previous.accountID = account.id
          previous.accountHandle = account.handle
          previous.mediaKindRaw = post.mediaKindRaw
          previous.analyticsState = post.analyticsState
          composition.selectedForPublish = false
          try? context.save()
          return (attempt, previous)
        }
        post.nextRefreshAt = .now
        post.trackingPausedByUser = false
        composition.selectedForPublish = false
      } else if post.platform == .medium {
        let confirmedStatus = outcome.publishStatus ?? MediumPublishingConnector.publishStatus(for: composition.visibility)
        post.remotePostID = remoteID.lowercased()
        post.analyticsState = .unavailable
        post.trackingPausedByUser = true
        post.mediumMetadata = PublishedPost.MediumMetadata(
          publicationKey: attempt.idempotencyKey,
          publishStatus: confirmedStatus,
          delayedNotice: nil
        )
        composition.selectedForPublish = false
      }
      context.insert(post)
      createdPost = post
    }

    try? context.save()
    return (attempt, createdPost)
  }

  func fetchAttempts(for compositionID: UUID) -> [PublicationAttempt] {
    let all = (try? context.fetch(FetchDescriptor<PublicationAttempt>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
    return all.filter { $0.compositionID == compositionID }
  }

  private func fetchPosts() -> [PublishedPost] {
    (try? context.fetch(FetchDescriptor<PublishedPost>())) ?? []
  }
}
