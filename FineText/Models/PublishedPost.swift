import Foundation
import SwiftData

enum TranslationTiming: String, CaseIterable, Codable, Sendable {
  case translateFirst
  case rewriteFirst
  case mixed
  case none

  var displayName: String {
    switch self {
    case .translateFirst: "Translated first"
    case .rewriteFirst: "Rewritten first"
    case .mixed: "Mixed order"
    case .none: "Original language"
    }
  }
}

enum RemotePostStatus: String, CaseIterable, Codable, Sendable {
  case live
  case processing
  case deletedRemotely
  case unknown

  var displayName: String {
    switch self {
    case .live: "Live"
    case .processing: "Processing"
    case .deletedRemotely: "Deleted remotely"
    case .unknown: "Unknown"
    }
  }
}

enum PostAnalyticsState: String, CaseIterable, Codable, Sendable {
  case active
  case unavailable
  case processing
  case reconnectRequired
  case revoked

  var displayName: String {
    switch self {
    case .active: "Active"
    case .unavailable: "Unavailable"
    case .processing: "Processing"
    case .reconnectRequired: "Reconnect"
    case .revoked: "Revoked"
    }
  }
}

/// Receipt and local analytics container for a successfully published post (or a manually attached live URL).
@Model final class PublishedPost {
  var id = UUID()
  var draftID: UUID?
  var runID: UUID?
  var compositionID: UUID?
  var attemptID: UUID?
  var platformRaw = PublishingPlatform.x.rawValue
  var accountID: UUID?
  var accountHandle = ""
  var workflowName = ""
  var workflowVersionNumber = 1
  var translationTimingRaw = TranslationTiming.none.rawValue
  var languageCode = "en"
  var mediaKindRaw = "text"
  var title = ""
  var caption = ""
  var approvedContentHash = ""
  var publishedURL = ""
  var remotePostID = ""
  var publishedAt = Date.now
  var remoteStatusRaw = RemotePostStatus.live.rawValue
  var analyticsStateRaw = PostAnalyticsState.active.rawValue
  var lastRefreshAttemptedAt: Date?
  var lastRefreshSucceededAt: Date?
  var nextRefreshAt: Date?
  /// Nil follows the 7-day limit. Pausing or resuming replaces it.
  var trackingPausedByUser: Bool?
  @Relationship(deleteRule: .cascade, inverse: \MetricSnapshot.post) var snapshots: [MetricSnapshot] = []

  init(
    draftID: UUID? = nil,
    runID: UUID? = nil,
    compositionID: UUID? = nil,
    attemptID: UUID? = nil,
    platform: PublishingPlatform,
    accountID: UUID? = nil,
    accountHandle: String,
    workflowName: String = "",
    workflowVersionNumber: Int = 1,
    translationTiming: TranslationTiming = .none,
    languageCode: String = "en",
    mediaKindRaw: String = "text",
    title: String,
    caption: String,
    approvedContentHash: String = "",
    publishedURL: String,
    remotePostID: String,
    publishedAt: Date = .now,
    analyticsState: PostAnalyticsState = .active
  ) {
    self.draftID = draftID
    self.runID = runID
    self.compositionID = compositionID
    self.attemptID = attemptID
    self.platformRaw = platform.rawValue
    self.accountID = accountID
    self.accountHandle = accountHandle
    self.workflowName = workflowName
    self.workflowVersionNumber = workflowVersionNumber
    self.translationTimingRaw = translationTiming.rawValue
    self.languageCode = languageCode
    self.mediaKindRaw = mediaKindRaw
    self.title = title
    self.caption = caption
    self.approvedContentHash = approvedContentHash
    self.publishedURL = publishedURL
    self.remotePostID = remotePostID
    self.publishedAt = publishedAt
    self.analyticsStateRaw = analyticsState.rawValue
  }

  var platform: PublishingPlatform {
    PublishingPlatform(rawValue: platformRaw) ?? .x
  }

  var translationTiming: TranslationTiming {
    TranslationTiming(rawValue: translationTimingRaw) ?? .none
  }

  var remoteStatus: RemotePostStatus {
    get { RemotePostStatus(rawValue: remoteStatusRaw) ?? .live }
    set { remoteStatusRaw = newValue.rawValue }
  }

  var analyticsState: PostAnalyticsState {
    get { PostAnalyticsState(rawValue: analyticsStateRaw) ?? .unavailable }
    set { analyticsStateRaw = newValue.rawValue }
  }

  /// Local device metadata for Medium publication receipts without altering the SwiftData schema.
  struct MediumMetadata: Codable, Equatable, Sendable {
    var publicationKey: String?
    /// Trusted publishStatus confirmed by Medium ("public", "unlisted", "draft").
    var publishStatus: String?
    /// Non-destructive notice shown when medium2 refresh is temporarily delayed.
    var delayedNotice: String?

    var isVerifiedPublic: Bool {
      publishStatus == "public" && !(publicationKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
  }

  private static func mediumMetadataKey(for postID: UUID) -> String {
    "mediumPost." + postID.uuidString
  }

  var mediumMetadata: MediumMetadata? {
    get {
      guard platform == .medium,
            let data = DefaultsKey.store.data(forKey: Self.mediumMetadataKey(for: id)) else { return nil }
      return try? JSONDecoder().decode(MediumMetadata.self, from: data)
    }
    set {
      let key = Self.mediumMetadataKey(for: id)
      if let newValue, let data = try? JSONEncoder().encode(newValue) {
        DefaultsKey.store.set(data, forKey: key)
      } else {
        DefaultsKey.store.removeObject(forKey: key)
      }
    }
  }

  var mediumPublishStatus: String? { mediumMetadata?.publishStatus }

  /// Account-free browser receipts can track a count without claiming API access.
  var manualAudienceMetric: MetricKey? {
    guard platform != .medium else { return nil }
    guard attemptID == nil, accountID == nil, !platform.isEmail, !publishedURL.isEmpty else { return nil }
    return audienceMetric
  }

  /// Independent capability: whether the user can log or edit manual stats on this post.
  var supportsManualMetrics: Bool {
    platform == .medium || manualAudienceMetric != nil || audienceMetric != nil
  }

  /// Independent capability: whether this post can run automated platform/provider refreshes.
  var supportsAutomaticCollection: Bool {
    guard !platform.isEmail else { return false }
    if platform == .medium {
      return accountID != nil
        && !remotePostID.trimmed.isEmpty
        && (mediumMetadata?.isVerifiedPublic == true)
    }
    return manualAudienceMetric == nil
  }

  // Counts round-trip through the server as JavaScript safe integers.
  static let audienceRange = 0...9_007_199_254_740_991

  var audienceMetric: MetricKey? {
    platform.isEmail ? nil : MetricKey.nativeKeys(for: platform).first ?? .views
  }

  func canEditCount(_ snapshot: MetricSnapshot) -> Bool {
    guard snapshot.postID == id, !snapshot.isGap, !snapshot.isProcessing else { return false }
    if platform == .medium {
      guard snapshot.manualEntryID != nil else { return false }
      return MetricKey.nativeKeys(for: .medium).contains { snapshot.value(for: $0) != nil }
    }
    // Earlier versions only allowed count entry on account-free browser posts.
    guard snapshot.manualEntryID != nil || (manualAudienceMetric != nil && snapshot.rawMetrics.count == 1),
          let metric = audienceMetric else { return false }
    return snapshot.value(for: metric) != nil
  }

  var manualCounts: [MetricSnapshot] {
    snapshots.filter(canEditCount).sorted { $0.capturedAt > $1.capturedAt }
  }

  func resolvedMediumStats(asOf date: Date? = nil) -> MediumStatsResolution {
    MediumStatsResolver.resolve(snapshots: snapshots, asOf: date)
  }

  var canEditTrackingAccount: Bool {
    guard platform != .medium else { return false }
    return PublishingPlatform.socialPlatforms.contains(platform) && !remotePostID.trimmed.isEmpty
  }

  func acceptsTrackingAccount(_ account: PublishingAccount) -> Bool {
    canEditTrackingAccount && account.platform == platform && account.analyticsPermission.canCollectAnalytics
      && (account.isSimulated ? FineTextSession.current != .normal : !account.remoteAccountID.trimmed.isEmpty)
  }

  static let trackingPeriod: TimeInterval = 7 * 86400

  /// Browser receipts, emails, and manual-only Medium stories have no automatic collection to pause.
  var canPauseTracking: Bool {
    supportsAutomaticCollection
  }

  var isTrackingPaused: Bool {
    canPauseTracking && (trackingPausedByUser ?? (Date.now.timeIntervalSince(publishedAt) >= Self.trackingPeriod))
  }

  enum TrackingStatus: Equatable {
    case chooseAccount, reconnect, unavailable, off, manualOnly
    case delayed(String)
    case on(next: Date)

    func label(now: Date = .now) -> String {
      switch self {
      case .chooseAccount: "Choose an account"
      case .reconnect: "Sign in again"
      case .unavailable: "Numbers aren’t available"
      case .off: "Tracking is off"
      case .manualOnly: "Manual stats"
      case .delayed: "Refresh delayed"
      case .on(let next):
        // The server looks for due posts every few minutes.
        next.timeIntervalSince(now) < 60 ? "Refreshing soon"
          : "Next refresh \(RelativeDateTimeFormatter().localizedString(for: next, relativeTo: now))"
      }
    }
  }

  /// Nil for non-Medium posts the user counts by hand and for emails.
  func trackingStatus(account: PublishingAccount?) -> TrackingStatus? {
    if platform == .medium {
      guard supportsAutomaticCollection, account != nil else { return .manualOnly }
      if [.reconnectRequired, .revoked].contains(analyticsState) {
        return .reconnect
      }
      if let notice = mediumMetadata?.delayedNotice, !notice.isEmpty {
        return .delayed(notice)
      }
      guard !isTrackingPaused, let nextRefreshAt else { return .off }
      return .on(next: nextRefreshAt)
    }
    guard canPauseTracking else { return nil }
    guard let account else { return canEditTrackingAccount ? .chooseAccount : .unavailable }
    if [.reconnectRequired, .revoked].contains(analyticsState) || [.expired, .revoked].contains(account.analyticsPermission) {
      return .reconnect
    }
    guard account.analyticsPermission.canCollectAnalytics else { return .unavailable }
    guard !isTrackingPaused, let nextRefreshAt else { return .off }
    return .on(next: nextRefreshAt)
  }

  var sortedSnapshots: [MetricSnapshot] {
    snapshots.sorted { $0.capturedAt < $1.capturedAt }
  }

  var latestSnapshot: MetricSnapshot? {
    sortedSnapshots.last(where: { !$0.isGap })
  }

  /// Opening sentence word count for hook-length analysis.
  var openingSentenceWordCount: Int {
    let firstSentence = caption
      .components(separatedBy: CharacterSet(charactersIn: ".!?\n。！？"))
      .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? caption
    return firstSentence
      .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
      .count
  }
}
