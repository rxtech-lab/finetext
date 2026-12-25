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

  /// Account-free browser receipts can track a count without claiming API access.
  var manualAudienceMetric: MetricKey? {
    guard attemptID == nil, accountID == nil, !platform.isEmail, !publishedURL.isEmpty else { return nil }
    return audienceMetric
  }

  // Counts round-trip through the server as JavaScript safe integers.
  static let audienceRange = 0...9_007_199_254_740_991

  var audienceMetric: MetricKey? {
    platform.isEmail ? nil : MetricKey.nativeKeys(for: platform).first ?? .views
  }

  func canEditCount(_ snapshot: MetricSnapshot) -> Bool {
    // Earlier versions only allowed count entry on account-free browser posts.
    guard snapshot.manualEntryID != nil || (manualAudienceMetric != nil && snapshot.rawMetrics.count == 1),
          snapshot.postID == id, let metric = audienceMetric else { return false }
    return snapshot.value(for: metric) != nil
  }

  var manualCounts: [MetricSnapshot] {
    snapshots.filter(canEditCount).sorted { $0.capturedAt > $1.capturedAt }
  }

  var canEditTrackingAccount: Bool {
    PublishingPlatform.socialPlatforms.contains(platform) && !remotePostID.trimmed.isEmpty
  }

  func acceptsTrackingAccount(_ account: PublishingAccount) -> Bool {
    canEditTrackingAccount && account.platform == platform && account.analyticsPermission.canCollectAnalytics
      && (account.isSimulated ? FineTextSession.current != .normal : !account.remoteAccountID.trimmed.isEmpty)
  }

  static let trackingPeriod: TimeInterval = 7 * 86400

  /// Browser receipts and emails have no automatic collection to pause.
  var canPauseTracking: Bool {
    manualAudienceMetric == nil && !platform.isEmail
  }

  var isTrackingPaused: Bool {
    canPauseTracking && (trackingPausedByUser ?? (Date.now.timeIntervalSince(publishedAt) >= Self.trackingPeriod))
  }

  enum TrackingStatus: Equatable {
    case chooseAccount, reconnect, unavailable, off
    case on(next: Date)

    func label(now: Date = .now) -> String {
      switch self {
      case .chooseAccount: "Choose an account"
      case .reconnect: "Sign in again"
      case .unavailable: "Numbers aren’t available"
      case .off: "Tracking is off"
      case .on(let next):
        // The server looks for due posts every few minutes.
        next.timeIntervalSince(now) < 60 ? "Refreshing soon"
          : "Next refresh \(RelativeDateTimeFormatter().localizedString(for: next, relativeTo: now))"
      }
    }
  }

  /// Nil for posts the user counts by hand and for emails.
  func trackingStatus(account: PublishingAccount?) -> TrackingStatus? {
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
