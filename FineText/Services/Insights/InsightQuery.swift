import Foundation

/// A read-only question about published posts. JSON-rendered components hold these instead of numbers,
/// so what they show follows the latest snapshots: `{"$query": {"metric": "audience", "group": "platform"}}`.
struct InsightQuery: Hashable, Sendable {
  enum Metric: String, CaseIterable, Sendable {
    /// Impressions, views or reach: whichever the platform reports.
    case audience
    case interactions, engagementRate, replyRate, readRatio, posts
    case impressions, views, reach, reads, likes, reactions, claps, replies, comments, reposts, quotes, shares, saves, watchTimeSeconds

    var isRate: Bool { self == .engagementRate || self == .replyRate || self == .readRatio }

    var title: String {
      switch self {
      case .audience: "Audience"
      case .interactions: "Interactions"
      case .engagementRate: "Engagement rate"
      case .replyRate: "Reply rate"
      case .readRatio: "Read ratio"
      case .posts: "Posts"
      default: MetricKey(rawValue: rawValue)?.displayName ?? rawValue
      }
    }

    var format: String {
      switch self {
      case .engagementRate, .replyRate, .readRatio: "percent"
      case .watchTimeSeconds: "duration"
      default: "number"
      }
    }
  }

  enum Group: String, CaseIterable, Sendable {
    case post, platform, account, flow, language, media, opening, translation, weekday, day, week

    var isTime: Bool { self == .day || self == .week }
    /// These keep their natural order instead of being ranked.
    var isOrdered: Bool { isTime || self == .weekday || self == .opening }

    var title: String {
      switch self {
      case .post: "Post"
      case .platform: "Platform"
      case .account: "Account"
      case .flow: "Flow"
      case .language: "Language"
      case .media: "Media"
      case .opening: "Opening"
      case .translation: "Translation"
      case .weekday: "Weekday"
      case .day: "Day"
      case .week: "Week"
      }
    }
  }

  enum Aggregate: String, CaseIterable, Sendable { case total, average, median }
  /// Over time, either the running total or what each period added to it.
  enum Trend: String, CaseIterable, Sendable { case total, gain }
  enum Select: String, CaseIterable, Sendable { case value, change, items, rows }

  var metrics: [Metric] = [.audience]
  var group: Group?
  var aggregate = Aggregate.total
  var trend = Trend.total
  /// Nil follows the dashboard's filters.
  var days: Int?
  var platform: PublishingPlatform?
  var flow: String?
  var language: String?
  var media: String?
  var limit: Int?
  var ascending = false
  var select: Select?

  var metric: Metric { metrics[0] }

  struct Invalid: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  static let marker = "$query"
  static let maxItems = 60

  init(_ metrics: Metric..., group: Group? = nil, aggregate: Aggregate = .total, trend: Trend = .total,
       limit: Int? = nil, select: Select? = nil) {
    self.metrics = metrics.isEmpty ? [.audience] : metrics
    self.group = group
    self.aggregate = aggregate
    self.trend = trend
    self.limit = limit
    self.select = select
  }

  /// Fails with a message an agent can act on.
  init(_ value: AgentUIValue) throws {
    guard let object = value.objectValue else { throw Invalid(message: "$query must be an object.") }
    let known: Set = ["metric", "metrics", "group", "aggregate", "trend", "days", "platform", "flow", "language", "media", "limit", "order", "select"]
    if let extra = object.keys.sorted().first(where: { !known.contains($0) }) {
      throw Invalid(message: "Unknown $query field \"\(extra)\". Use \(known.sorted().joined(separator: ", ")).")
    }
    func parse<T: RawRepresentable & CaseIterable>(_ key: String, _ raw: String) throws -> T where T.RawValue == String {
      guard let result = T(rawValue: raw) else {
        throw Invalid(message: "Unknown \(key) \"\(raw)\". Use \(T.allCases.map(\.rawValue).joined(separator: ", ")).")
      }
      return result
    }
    func option<T: RawRepresentable & CaseIterable>(_ key: String) throws -> T? where T.RawValue == String {
      switch object[key] {
      case nil, .null: return nil
      case .string(let raw): return try parse(key, raw)
      default: throw Invalid(message: "\(key) must be text.")
      }
    }
    let names = object["metrics"]?.arrayValue?.compactMap(\.stringValue) ?? [object["metric"]?.stringValue].compactMap { $0 }
    guard !names.isEmpty, names.count <= 6 else { throw Invalid(message: "$query needs a metric, or up to 6 metrics for table rows.") }
    metrics = try names.map { try parse("metric", $0) }
    group = try option("group")
    aggregate = try option("aggregate") ?? .total
    trend = try option("trend") ?? .total
    select = try option("select")
    if let raw = object["platform"]?.stringValue {
      guard let match = PublishingPlatform(rawValue: raw.lowercased()) else {
        throw Invalid(message: "Unknown platform \"\(raw)\". Use \(PublishingPlatform.socialPlatforms.map(\.rawValue).joined(separator: ", ")).")
      }
      platform = match
    }
    flow = object["flow"]?.stringValue
    language = object["language"]?.stringValue
    media = object["media"]?.stringValue
    if let number = object["days"]?.numberValue { days = Int(min(3650, max(1, number))) }
    if let number = object["limit"]?.numberValue { limit = Int(min(Double(Self.maxItems), max(1, number))) }
    switch object["order"]?.stringValue {
    case nil, "descending": break
    case "ascending": ascending = true
    case .some(let raw): throw Invalid(message: "Unknown order \"\(raw)\". Use ascending or descending.")
    }
    if metric.isRate && trend == .gain { throw Invalid(message: "A rate has no gain. Use trend total.") }
    if (select == .items || select == .rows) && group == nil { throw Invalid(message: "Choose a group for \(select!.rawValue).") }
  }

  /// The JSON a component stores.
  var json: AgentUIValue {
    var object: [String: AgentUIValue] = metrics.count == 1
      ? ["metric": .string(metric.rawValue)] : ["metrics": .array(metrics.map { .string($0.rawValue) })]
    if let group { object["group"] = .string(group.rawValue) }
    if aggregate != .total { object["aggregate"] = .string(aggregate.rawValue) }
    if trend != .total { object["trend"] = .string(trend.rawValue) }
    if let days { object["days"] = .number(Double(days)) }
    if let platform { object["platform"] = .string(platform.rawValue) }
    if let flow { object["flow"] = .string(flow) }
    if let language { object["language"] = .string(language) }
    if let media { object["media"] = .string(media) }
    if let limit { object["limit"] = .number(Double(limit)) }
    if ascending { object["order"] = .string("ascending") }
    if let select { object["select"] = .string(select.rawValue) }
    return .object([Self.marker: .object(object)])
  }
}

/// What the whole dashboard is filtered to. A query's own filters win.
struct InsightScope: Codable, Hashable, Sendable {
  static let periods = [7, 14, 30, 90, 365]
  var days = 30
  var platform: PublishingPlatform?

  static func periodTitle(_ days: Int) -> String { days == 365 ? "Last year" : "Last \(days) days" }
}

/// Decoded once from the saved posts, so drawing a component never touches the store.
struct InsightDataset: Sendable {
  struct Observation: Sendable {
    let observationID: UUID
    let date: Date
    let source: MetricObservationSource
    let metrics: [String: Int]

    init(
      observationID: UUID = UUID(),
      date: Date,
      source: MetricObservationSource = .automatic,
      metrics: [String: Int]
    ) {
      self.observationID = observationID
      self.date = date
      self.source = source
      self.metrics = metrics
    }

    func value(_ metric: InsightQuery.Metric, platform: PublishingPlatform? = nil) -> Double? {
      func first(_ keys: MetricKey...) -> Int? { keys.lazy.compactMap { metrics[$0.rawValue] }.first }
      switch metric {
      case .posts: return 1
      case .audience:
        if platform == .medium { return metrics["views"].map(Double.init) }
        return first(.impressions, .views, .reach).map(Double.init)
      case .interactions:
        if platform == .medium || metrics["claps"] != nil {
          guard let claps = metrics["claps"], let responses = metrics["comments"] else { return nil }
          return Double(claps + responses)
        }
        let parts = [first(.likes, .reactions), first(.replies, .comments), first(.reposts, .shares)].compactMap { $0 }
        return parts.isEmpty ? nil : Double(parts.reduce(0, +))
      case .engagementRate, .replyRate, .readRatio:
        guard let parts = rateParts(metric, platform: platform), parts.whole > 0 else { return nil }
        return parts.part / parts.whole
      default: return metrics[metric.rawValue].map(Double.init)
      }
    }

    func rateParts(_ metric: InsightQuery.Metric, platform: PublishingPlatform? = nil) -> (part: Double, whole: Double)? {
      if metric == .readRatio {
        guard let reads = metrics["reads"], let views = metrics["views"], views > 0 else { return nil }
        return (Double(reads), Double(views))
      }
      if platform == .medium {
        guard let views = metrics["views"], views > 0 else { return nil }
        if metric == .replyRate {
          guard let responses = metrics["comments"] else { return nil }
          return (Double(responses), Double(views))
        }
        guard let claps = metrics["claps"], let responses = metrics["comments"] else { return nil }
        return (Double(claps + responses), Double(views))
      }
      let part = metric == .replyRate ? (metrics["replies"] ?? metrics["comments"]).map(Double.init) : value(.interactions, platform: platform)
      guard let part, let whole = value(.audience, platform: platform) else { return nil }
      return (part, whole)
    }
  }

  struct Post: Sendable {
    let id: UUID
    let title: String
    let platform: PublishingPlatform
    let account: String
    let flow: String
    let language: String
    let media: String
    let openingWords: Int
    let translation: String
    let publishedAt: Date
    /// Measured snapshots, oldest first. Gaps and processing states are left out.
    let observations: [Observation]

    /// Platforms report running totals, so the last measurement stands until the next.
    func observation(asOf date: Date) -> Observation? { observations.last { $0.date <= date } }

    /// Shared per-metric Medium resolution at or before `date` without leaking future observations.
    func resolvedMedium(asOf date: Date) -> MediumStatsResolution {
      let inputs = observations.map { obs in
        var parsed: [MetricKey: Int] = [:]
        for (raw, val) in obs.metrics {
          if let key = MetricKey(rawValue: raw) { parsed[key] = val }
        }
        return MetricObservationInput(id: obs.observationID, capturedAt: obs.date, source: obs.source, metrics: parsed)
      }
      return MediumStatsResolver.resolve(observations: inputs, asOf: date)
    }

    func value(_ metric: InsightQuery.Metric, asOf date: Date) -> Double? {
      if platform == .medium {
        let resolved = resolvedMedium(asOf: date)
        switch metric {
        case .posts: return 1
        case .audience, .views: return resolved.value(for: .views).map(Double.init)
        case .reads: return resolved.value(for: .reads).map(Double.init)
        case .claps: return resolved.value(for: .claps).map(Double.init)
        case .comments: return resolved.value(for: .comments).map(Double.init)
        case .interactions: return resolved.interactions.map(Double.init)
        case .readRatio: return resolved.readRatio
        case .engagementRate: return resolved.engagementRate
        case .replyRate: return resolved.replyRate
        default: return nil
        }
      }
      return observation(asOf: date)?.value(metric, platform: platform)
    }

    func rateParts(_ metric: InsightQuery.Metric, asOf date: Date) -> (part: Double, whole: Double)? {
      if platform == .medium {
        let resolved = resolvedMedium(asOf: date)
        switch metric {
        case .readRatio: return resolved.readRatioParts
        case .engagementRate: return resolved.engagementRateParts
        case .replyRate: return resolved.replyRateParts
        default: return nil
        }
      }
      return observation(asOf: date)?.rateParts(metric, platform: platform)
    }
  }

  let posts: [Post]
  let updatedAt: Date?

  init(posts: [Post]) {
    self.posts = posts
    updatedAt = posts.compactMap { $0.observations.last?.date }.max()
  }

  @MainActor init(_ posts: [PublishedPost]) {
    self.init(posts: posts.filter { !$0.platform.isEmail }.map { post in
      let title = post.title.trimmed
      return Post(id: post.id, title: title.isEmpty ? String(post.caption.trimmed.prefix(60)) : title, platform: post.platform,
        account: post.accountHandle.isEmpty ? post.platform.displayName : post.accountHandle,
        flow: post.workflowName.isEmpty ? "No flow" : post.workflowName,
        language: post.languageCode == "und" ? "Unknown"
          : Locale.current.localizedString(forLanguageCode: post.languageCode) ?? post.languageCode.uppercased(),
        media: post.mediaKindRaw.localizedCaseInsensitiveContains("video") ? "Video"
          : post.mediaKindRaw.localizedCaseInsensitiveContains("image") ? "Image" : "Text",
        openingWords: post.openingSentenceWordCount, translation: post.translationTiming.displayName,
        publishedAt: post.publishedAt,
        observations: post.sortedSnapshots.filter { !$0.isGap && !$0.isProcessing }.map {
          Observation(
            observationID: $0.id,
            date: $0.capturedAt,
            source: $0.observationSource,
            metrics: $0.rawMetrics.compactMapValues { $0 }
          )
        })
    })
  }

  func posts(in scope: InsightScope, query: InsightQuery? = nil, now: Date = .now, previous: Bool = false) -> [Post] {
    let length = Double(query?.days ?? scope.days) * 86400
    let end = previous ? now.addingTimeInterval(-length) : now
    let start = end.addingTimeInterval(-length)
    let platform = query?.platform ?? scope.platform
    return posts.filter { post in
      post.publishedAt > start && post.publishedAt <= end
        && (platform == nil || post.platform == platform)
        && (query?.flow.map { post.flow.localizedCaseInsensitiveCompare($0) == .orderedSame } ?? true)
        && (query?.language.map { post.language.localizedCaseInsensitiveCompare(Locale.current.localizedString(forLanguageCode: $0) ?? $0) == .orderedSame } ?? true)
        && (query?.media.map { post.media.localizedCaseInsensitiveCompare($0) == .orderedSame } ?? true)
    }
  }
}

struct InsightResult: Sendable {
  struct Item: Sendable {
    let label: String
    let values: [Double?]
    let postCount: Int
    var date: Date?
  }
  var value: Double?
  var previous: Double?
  var items: [Item] = []
  var postCount = 0
  /// Posts with at least one measurement. The rest are never counted as zero.
  var measuredCount = 0
}

extension InsightDataset {
  func run(_ query: InsightQuery, scope: InsightScope, now: Date = .now) -> InsightResult {
    let selected = posts(in: scope, query: query, now: now)
    var result = InsightResult(value: reduce(selected, query.metric, query.aggregate, asOf: now),
                               postCount: selected.count, measuredCount: selected.count { !$0.observations.isEmpty })
    result.previous = reduce(posts(in: scope, query: query, now: now, previous: true), query.metric, query.aggregate, asOf: now)
    guard let group = query.group else { return result }

    if group.isTime {
      result.items = timeline(selected, query, days: query.days ?? scope.days, now: now)
      return result
    }
    var order: [String] = []
    var groups: [String: [Post]] = [:]
    for post in selected {
      let key = group == .post ? post.id.uuidString : label(post, group)
      if groups[key] == nil { order.append(key) }
      groups[key, default: []].append(post)
    }
    var items = order.map { key in
      let members = groups[key]!
      return InsightResult.Item(label: group == .post ? members[0].title : key,
                                values: query.metrics.map { reduce(members, $0, query.aggregate, asOf: now) }, postCount: members.count)
    }.filter { $0.values.contains { $0 != nil } }
    if group.isOrdered {
      let names = group == .weekday ? Self.weekdays : Self.openings
      items.sort { (names.firstIndex(of: $0.label) ?? 0) < (names.firstIndex(of: $1.label) ?? 0) }
    } else {
      items.sort { a, b in
        // Unmeasured rows go last either way.
        guard let x = a.values[0], let y = b.values[0] else { return a.values[0] != nil && b.values[0] == nil }
        return x == y ? a.label < b.label : query.ascending ? x < y : x > y
      }
    }
    result.items = Array(items.prefix(query.limit ?? 8))
    return result
  }

  private static let openings = ["Up to 12 words", "Over 12 words"]
  private static var weekdays: [String] {
    let calendar = Calendar.current, names = calendar.shortWeekdaySymbols
    return (0..<7).map { names[(calendar.firstWeekday - 1 + $0) % 7] }
  }

  private func label(_ post: Post, _ group: InsightQuery.Group) -> String {
    switch group {
    case .post: post.title
    case .platform: post.platform.displayName
    case .account: post.account
    case .flow: post.flow
    case .language: post.language
    case .media: post.media
    case .opening: Self.openings[post.openingWords <= 12 ? 0 : 1]
    case .translation: post.translation
    case .weekday: Calendar.current.shortWeekdaySymbols[Calendar.current.component(.weekday, from: post.publishedAt) - 1]
    case .day, .week: ""
    }
  }

  private func reduce(_ posts: [Post], _ metric: InsightQuery.Metric, _ aggregate: InsightQuery.Aggregate, asOf date: Date) -> Double? {
    if metric == .posts { return Double(posts.count) }
    if metric.isRate, aggregate == .total {
      // Weighted by audience, so one small post can't swing the rate.
      let parts = posts.compactMap { $0.rateParts(metric, asOf: date) }
      let whole = parts.reduce(0) { $0 + $1.whole }
      return whole > 0 ? parts.reduce(0) { $0 + $1.part } / whole : nil
    }
    let values = posts.compactMap { $0.value(metric, asOf: date) }.sorted()
    guard !values.isEmpty else { return nil }
    switch aggregate {
    case .total: return values.reduce(0, +)
    case .average: return tidy(values.reduce(0, +) / Double(values.count), metric)
    case .median:
      let middle = values.count / 2
      return values.count % 2 == 1 ? values[middle] : tidy((values[middle - 1] + values[middle]) / 2, metric)
    }
  }

  /// A fraction of a view says nothing once the counts are in the hundreds.
  private func tidy(_ value: Double, _ metric: InsightQuery.Metric) -> Double {
    metric.isRate || value < 100 ? value : value.rounded()
  }

  private func timeline(_ posts: [Post], _ query: InsightQuery, days: Int, now: Date) -> [InsightResult.Item] {
    let calendar = Calendar.current
    // A year of days is more marks than a card can show.
    let unit: Calendar.Component = query.group == .week || days > 92 ? .weekOfYear : .day
    guard let first = calendar.dateInterval(of: unit, for: now.addingTimeInterval(-Double(days) * 86400))?.start else { return [] }
    var items: [InsightResult.Item] = []
    var start = first
    var before: [Double?] = query.metrics.map { _ in nil }
    while start <= now, let end = calendar.date(byAdding: unit, value: 1, to: start) {
      let live = posts.filter { $0.publishedAt < end }
      let totals = query.metrics.map { metric in live.isEmpty ? (metric == .posts ? 0 : nil) : reduce(live, metric, query.aggregate, asOf: min(end, now)) }
      let values = query.trend == .total ? totals : zip(totals, before).map { total, before in total.map { max(0, $0 - (before ?? 0)) } }
      items.append(.init(label: start.formatted(.dateTime.month(.abbreviated).day()), values: values,
                         postCount: live.count { $0.publishedAt >= start }, date: start))
      before = totals
      start = end
    }
    return Array(items.suffix(query.limit ?? (InsightQuery.maxItems * 2)))
  }
}

// MARK: - Filling a JSON-render spec

extension AgentUISpec {
  /// The queries in the spec, or the first thing wrong with one of them.
  func insightQueries() throws -> [InsightQuery] {
    var queries: [InsightQuery] = []
    func visit(_ value: AgentUIValue) throws {
      if let query = value[InsightQuery.marker] { return queries.append(try InsightQuery(query)) }
      switch value {
      case .array(let values): try values.forEach(visit)
      case .object(let object): for key in object.keys.sorted() { try visit(object[key]!) }
      default: break
      }
    }
    for id in elements.keys.sorted() { try visit(.object(elements[id]!.props)) }
    return queries
  }

  var hasInsightQueries: Bool {
    func contains(_ value: AgentUIValue) -> Bool {
      switch value {
      case .array(let values): values.contains(where: contains)
      case .object(let object): object[InsightQuery.marker] != nil || object.values.contains(where: contains)
      default: false
      }
    }
    return elements.values.contains { $0.props.values.contains(where: contains) }
  }

  /// Replaces each `$query` with its current answer. `isEmpty` means none of them had one.
  func filled(with data: InsightDataset, scope: InsightScope, now: Date = .now) -> (spec: AgentUISpec, isEmpty: Bool) {
    var asked = false, answered = false
    func fill(_ value: AgentUIValue, prop: String) -> AgentUIValue {
      if let raw = value[InsightQuery.marker] {
        asked = true
        guard let query = try? InsightQuery(raw) else { return .null }
        let result = data.run(query, scope: scope, now: now)
        let select = query.select ?? (query.group == nil ? (prop == "detail" ? .change : .value) : prop == "rows" ? .rows : .items)
        switch select {
        case .value:
          if result.value != nil && result.postCount > 0 { answered = true }
          return result.value.map { .number($0) } ?? .null
        case .change:
          return .string(result.changeText(query.metric, days: query.days ?? scope.days))
        case .items:
          if result.postCount > 0 && result.items.contains(where: { $0.values[0] != nil }) { answered = true }
          return .array(result.items.map(\.json))
        case .rows:
          if !result.items.isEmpty { answered = true }
          return .array(result.items.map { $0.row(query.metrics) })
        }
      }
      switch value {
      case .array(let values): return .array(values.map { fill($0, prop: prop) })
      case .object(let object): return .object(Dictionary(uniqueKeysWithValues: object.map { ($0, fill($1, prop: $0)) }))
      default: return value
      }
    }
    let filled = elements.mapValues { element in
      AgentUIElement(type: element.type, props: Dictionary(uniqueKeysWithValues: element.props.map { ($0, fill($1, prop: $0)) }),
                     children: element.children)
    }
    return (AgentUISpec(root: root, elements: filled), asked && !answered)
  }
}

extension InsightResult {
  func changeText(_ metric: InsightQuery.Metric, days: Int) -> String {
    let posts = "\(postCount) post\(postCount == 1 ? "" : "s")"
    guard let value, let previous, previous > 0 else { return metric == .posts ? "None in the \(days) days before" : posts }
    let change = (value - previous) / previous
    let amount = abs(change).formatted(.percent.precision(.fractionLength(0)))
    return abs(change) < 0.005 ? "No change from the previous \(days) days" : "\(change > 0 ? "↑" : "↓") \(amount) from the previous \(days) days"
  }
}

private extension InsightResult.Item {
  var json: AgentUIValue {
    var object: [String: AgentUIValue] = ["label": .string(label), "value": values[0].map { .number($0) } ?? .null,
                                          "posts": .number(Double(postCount))]
    if let date { object["date"] = .number(date.timeIntervalSince1970) }
    return .object(object)
  }

  func row(_ metrics: [InsightQuery.Metric]) -> AgentUIValue {
    var cells: [String: AgentUIValue] = ["label": .string(label), "posts": .number(Double(postCount))]
    for (metric, value) in zip(metrics, values) { cells[metric.rawValue] = value.map { .number($0) } ?? .null }
    return .object(["cells": .object(cells)])
  }
}
