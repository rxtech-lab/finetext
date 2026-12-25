import Foundation
import SwiftData

enum MetricPeriodKind: String, CaseIterable, Codable, Sendable {
  case cumulative
  case interval

  var displayName: String {
    switch self {
    case .cumulative: "Cumulative totals"
    case .interval: "Interval measurements"
    }
  }
}

/// Platform-native measurement key. Keeps views, reach, impressions, likes, reactions, etc. strictly distinct.
enum MetricKey: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
  case impressions
  case views
  case reach
  case likes
  case reactions
  case replies
  case comments
  case reposts
  case quotes
  case shares
  case saves
  case watchTimeSeconds

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .impressions: "Impressions"
    case .views: "Views"
    case .reach: "Reach"
    case .likes: "Likes"
    case .reactions: "Reactions"
    case .replies: "Replies"
    case .comments: "Comments"
    case .reposts: "Reposts"
    case .quotes: "Quotes"
    case .shares: "Shares"
    case .saves: "Saves"
    case .watchTimeSeconds: "Watch Time (s)"
    }
  }

  static func nativeKeys(for platform: PublishingPlatform) -> [MetricKey] {
    switch platform {
    case .x: [.impressions, .likes, .replies, .reposts, .quotes, .saves]
    case .threads: [.views, .likes, .replies, .reposts, .quotes]
    case .instagram: [.views, .reach, .likes, .comments, .shares, .saves]
    case .facebook: [.reach, .reactions, .comments, .shares]
    case .linkedin: [.impressions, .reactions, .comments, .reposts]
    case .youtube: [.views, .likes, .comments, .watchTimeSeconds]
    case .tiktok: [.views, .likes, .comments, .shares]
    case .gmail, .outlook, .custom: []
    }
  }
}

/// A single timestamped local performance observation.
/// Distinguishes `0` (measured zero), `nil` (`—` unavailable), `isGap` (missed observation), and `isProcessing` (platform delayed).
@Model final class MetricSnapshot {
  var id = UUID()
  var postID = UUID()
  var capturedAt = Date.now
  var hoursSincePublish: Double = 0
  var periodKindRaw = MetricPeriodKind.cumulative.rawValue
  /// JSON-encoded `[String: Int?]` keyed by `MetricKey.rawValue`. Missing key or null means unavailable (`—`).
  var metricsData = Data()
  /// Request ID of a hand-entered count. Platform observations never have one.
  var manualEntryID: UUID?
  var isGap = false
  var isProcessing = false
  var post: PublishedPost?

  init(
    postID: UUID,
    capturedAt: Date = .now,
    hoursSincePublish: Double = 0,
    periodKind: MetricPeriodKind = .cumulative,
    metrics: [MetricKey: Int?] = [:],
    isGap: Bool = false,
    isProcessing: Bool = false
  ) {
    self.postID = postID
    self.capturedAt = capturedAt
    self.hoursSincePublish = hoursSincePublish
    self.periodKindRaw = periodKind.rawValue
    self.isGap = isGap
    self.isProcessing = isProcessing
    let raw = Dictionary(uniqueKeysWithValues: metrics.map { ($0.key.rawValue, $0.value) })
    self.metricsData = (try? JSONEncoder().encode(raw)) ?? Data()
  }

  var periodKind: MetricPeriodKind {
    MetricPeriodKind(rawValue: periodKindRaw) ?? .cumulative
  }

  var rawMetrics: [String: Int?] {
    get { (try? JSONDecoder().decode([String: Int?].self, from: metricsData)) ?? [:] }
    set { metricsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
  }

  func value(for key: MetricKey) -> Int? {
    guard !isGap, !isProcessing else { return nil }
    return rawMetrics[key.rawValue] ?? nil
  }

  func formattedValue(for key: MetricKey) -> String {
    if isProcessing { return "Processing" }
    if isGap { return "No data" }
    guard let value = value(for: key) else { return "—" }
    return value.formatted()
  }
}
