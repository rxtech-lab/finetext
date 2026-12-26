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

enum MetricObservationSource: String, Codable, Hashable, Sendable {
  case manual
  case automatic

  var displayName: String {
    switch self {
    case .manual: "Manual"
    case .automatic: "Automatic"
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
  case claps
  case replies
  case comments
  case reposts
  case quotes
  case shares
  case saves
  case watchTimeSeconds
  case reads, averageStaySeconds, finishPercent

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .impressions: "Impressions"
    case .views: "Views"
    case .reach: "Reach"
    case .likes: "Likes"
    case .reactions: "Reactions"
    case .claps: "Claps"
    case .replies: "Replies"
    case .comments: "Comments"
    case .reposts: "Reposts"
    case .quotes: "Quotes"
    case .shares: "Shares"
    case .saves: "Saves"
    case .watchTimeSeconds: "Watch Time (s)"
    case .reads: "Reads"
    case .averageStaySeconds: "Avg. stay (s)"
    case .finishPercent: "Finish rate (%)"
    }
  }

  /// Platform-aware label: Medium displays `.comments` as "Responses" while other platforms keep "Comments".
  func displayName(for platform: PublishingPlatform) -> String {
    if platform == .medium && self == .comments { return "Responses" }
    return displayName
  }

  static func nativeKeys(for platform: PublishingPlatform) -> [MetricKey] {
    switch platform {
    case .x: [.impressions, .likes, .replies, .reposts, .quotes, .saves]
    case .flowcyBlog: [.reads, .likes, .averageStaySeconds, .finishPercent]
    case .threads: [.views, .likes, .replies, .reposts, .quotes]
    case .instagram: [.views, .reach, .likes, .comments, .shares, .saves]
    case .facebook: [.reach, .reactions, .comments, .shares]
    case .linkedin: [.impressions, .reactions, .comments, .reposts]
    case .youtube: [.views, .likes, .comments, .watchTimeSeconds]
    case .tiktok: [.views, .likes, .comments, .shares]
    case .medium: [.views, .reads, .claps, .comments]
    case .gmail, .outlook, .custom: []
    }
  }
}

/// Resolved single-metric measurement with its capture time, source, and originating observation ID.
struct MetricMeasurement: Hashable, Sendable {
  let key: MetricKey
  let value: Int
  let capturedAt: Date
  let source: MetricObservationSource
  let observationID: UUID
}

/// Value-type observation input used by `MediumStatsResolver` across Published, Insights, and Reports.
struct MetricObservationInput: Hashable, Sendable {
  let id: UUID
  let capturedAt: Date
  let source: MetricObservationSource
  let metrics: [MetricKey: Int]
  let isGap: Bool
  let isProcessing: Bool

  init(
    id: UUID,
    capturedAt: Date,
    source: MetricObservationSource,
    metrics: [MetricKey: Int],
    isGap: Bool = false,
    isProcessing: Bool = false
  ) {
    self.id = id
    self.capturedAt = capturedAt
    self.source = source
    self.metrics = metrics
    self.isGap = isGap
    self.isProcessing = isProcessing
  }

  init(_ snapshot: MetricSnapshot) {
    self.id = snapshot.id
    self.capturedAt = snapshot.capturedAt
    self.source = snapshot.observationSource
    var parsed: [MetricKey: Int] = [:]
    for (rawKey, rawValue) in snapshot.rawMetrics {
      if let key = MetricKey(rawValue: rawKey), let value = rawValue {
        parsed[key] = value
      }
    }
    self.metrics = parsed
    self.isGap = snapshot.isGap
    self.isProcessing = snapshot.isProcessing
  }
}

/// Deterministic per-metric resolution for Medium stories supporting sparse manual and automatic observations.
/// Derived metrics and rates are only computed when all required inputs share the exact same `observationID`.
struct MediumStatsResolution: Hashable, Sendable {
  let measurements: [MetricKey: MetricMeasurement]

  var isEmpty: Bool { measurements.isEmpty }

  func measurement(for key: MetricKey) -> MetricMeasurement? {
    measurements[key]
  }

  func value(for key: MetricKey) -> Int? {
    measurements[key]?.value
  }

  var latestCapturedAt: Date? {
    measurements.values.map(\.capturedAt).max()
  }

  /// Claps + Responses when both come from the exact same original observation.
  var interactions: Int? {
    guard let claps = measurements[.claps],
          let responses = measurements[.comments],
          claps.observationID == responses.observationID else { return nil }
    return claps.value + responses.value
  }

  /// Reads / Views when both come from the exact same original observation and Views > 0.
  var readRatioParts: (part: Double, whole: Double)? {
    guard let reads = measurements[.reads],
          let views = measurements[.views],
          reads.observationID == views.observationID,
          views.value > 0 else { return nil }
    return (Double(reads.value), Double(views.value))
  }

  var readRatio: Double? {
    guard let parts = readRatioParts else { return nil }
    return parts.part / parts.whole
  }

  /// (Claps + Responses) / Views when all three come from the exact same original observation and Views > 0.
  var engagementRateParts: (part: Double, whole: Double)? {
    guard let claps = measurements[.claps],
          let responses = measurements[.comments],
          let views = measurements[.views],
          claps.observationID == views.observationID,
          responses.observationID == views.observationID,
          views.value > 0 else { return nil }
    return (Double(claps.value + responses.value), Double(views.value))
  }

  var engagementRate: Double? {
    guard let parts = engagementRateParts else { return nil }
    return parts.part / parts.whole
  }

  /// Responses / Views when both come from the exact same original observation and Views > 0.
  var replyRateParts: (part: Double, whole: Double)? {
    guard let responses = measurements[.comments],
          let views = measurements[.views],
          responses.observationID == views.observationID,
          views.value > 0 else { return nil }
    return (Double(responses.value), Double(views.value))
  }

  var replyRate: Double? {
    guard let parts = replyRateParts else { return nil }
    return parts.part / parts.whole
  }
}

enum MediumStatsResolver {
  static let supportedKeys: [MetricKey] = [.views, .reads, .claps, .comments]

  static func resolve(observations: [MetricObservationInput], asOf date: Date? = nil) -> MediumStatsResolution {
    let eligible = observations.filter { obs in
      !obs.isGap && !obs.isProcessing && (date.map { obs.capturedAt <= $0 } ?? true)
    }
    // Highest capturedAt wins; on equal timestamps, manual beats automatic; deterministic UUID tie-break.
    let prioritized = eligible.sorted { lhs, rhs in
      if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt > rhs.capturedAt }
      if lhs.source != rhs.source { return lhs.source == .manual }
      return lhs.id.uuidString > rhs.id.uuidString
    }

    var resolved: [MetricKey: MetricMeasurement] = [:]
    for key in supportedKeys {
      if let match = prioritized.first(where: { $0.metrics[key] != nil }), let value = match.metrics[key] {
        resolved[key] = MetricMeasurement(
          key: key,
          value: value,
          capturedAt: match.capturedAt,
          source: match.source,
          observationID: match.id
        )
      }
    }
    return MediumStatsResolution(measurements: resolved)
  }

  static func resolve(snapshots: [MetricSnapshot], asOf date: Date? = nil) -> MediumStatsResolution {
    resolve(observations: snapshots.map(MetricObservationInput.init), asOf: date)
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
    id: UUID = UUID(),
    postID: UUID,
    capturedAt: Date = .now,
    hoursSincePublish: Double = 0,
    periodKind: MetricPeriodKind = .cumulative,
    metrics: [MetricKey: Int?] = [:],
    isGap: Bool = false,
    isProcessing: Bool = false
  ) {
    self.id = id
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

  var observationSource: MetricObservationSource {
    manualEntryID != nil ? .manual : .automatic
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
