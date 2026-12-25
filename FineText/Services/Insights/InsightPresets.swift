import Foundation

/// A ready-made dashboard for one thing a user may want to track.
struct InsightLayout: Identifiable, Sendable {
  let id: String
  let title: String
  let summary: String
  let symbol: String
  let widgets: [InsightWidget]

  private init(_ id: String, _ title: String, _ symbol: String, _ summary: String, _ items: [(String, Int, Int)]) {
    self.id = id
    self.title = title
    self.summary = summary
    self.symbol = symbol
    widgets = items.map { item in InsightWidget(InsightComponent.presets.first { $0.id == item.0 }!, width: item.1, height: item.2) }
  }

  static let overview = InsightLayout("overview", "Overview", "square.grid.2x2", "Your key numbers, the trend and the posts behind them.", [
    ("audience", 1, 1), ("interactions", 1, 1), ("engagement-rate", 1, 1), ("posts-published", 1, 1),
    ("audience-trend", 3, 2), ("audience-by-platform", 1, 2), ("top-posts", 3, 2), ("best-days", 1, 2),
  ])

  static let all = [
    overview,
    InsightLayout("growth", "Audience Growth", "chart.line.uptrend.xyaxis", "How fast your audience is growing, and what each week added.", [
      ("audience-trend", 4, 2), ("audience", 1, 1), ("average-audience", 1, 1), ("audience-gain", 2, 2),
      ("posts-published", 1, 1), ("engagement-rate", 1, 1), ("audience-by-platform", 2, 2), ("posts-per-week", 2, 2),
    ]),
    InsightLayout("engagement", "Engagement", "bubble.left.and.bubble.right", "What people reply to, share and like.", [
      ("engagement-rate", 1, 1), ("reply-rate", 1, 1), ("interactions", 1, 1), ("replies", 1, 1),
      ("engagement-trend", 2, 2), ("best-days", 2, 2), ("most-discussed", 2, 2), ("opening-length", 2, 2),
    ]),
    InsightLayout("experiments", "Content Experiments", "flask", "Compare flows, formats, openings and translation order.", [
      ("engagement-by-flow", 2, 2), ("engagement-by-media", 2, 2), ("opening-length", 2, 2), ("translation-order", 2, 2),
      ("flow-table", 4, 2),
    ]),
    InsightLayout("platforms", "Platform Comparison", "rectangle.3.group", "See where your posts do best.", [
      ("audience-by-platform", 2, 2), ("engagement-by-platform", 2, 2), ("platform-table", 4, 2), ("audience-by-language", 2, 2), ("best-days", 2, 2),
    ]),
  ]
}

extension InsightComponent {
  static let presets: [InsightComponent] = [
    stat("audience", "Audience", "Impressions, views or reach, as each platform reports them.", .audience),
    stat("interactions", "Interactions", "Likes, replies and reposts together.", .interactions),
    stat("engagement-rate", "Engagement Rate", "Interactions as a share of audience.", .engagementRate),
    stat("reply-rate", "Reply Rate", "Replies as a share of audience.", .replyRate),
    stat("replies", "Replies", "Replies on platforms that count them.", .replies),
    stat("average-audience", "Average Audience", "The average audience of one post.", .audience, aggregate: .average),
    stat("posts-published", "Posts Published", "Posts you published in this period.", .posts),

    chart("audience-trend", "Audience Over Time", "Total audience of the posts published in this period.", .trends, .lineChart, .audience, group: .day, width: 3),
    chart("audience-gain", "New Audience", "What each day added.", .trends, .columnChart, .audience, group: .day, trend: .gain),
    chart("engagement-trend", "Engagement Over Time", "Engagement rate of the posts published in this period.", .trends, .lineChart, .engagementRate, group: .day),
    chart("posts-per-week", "Posts per Week", "How often you publish.", .trends, .columnChart, .posts, group: .week, trend: .gain),

    chart("audience-by-platform", "Audience by Platform", "Total audience on each platform.", .comparisons, .barChart, .audience, group: .platform),
    chart("engagement-by-platform", "Engagement by Platform", "Median engagement rate on each platform.", .comparisons, .barChart, .engagementRate, group: .platform, aggregate: .median),
    chart("engagement-by-flow", "Engagement by Flow", "Median engagement rate of posts made with each flow.", .comparisons, .barChart, .engagementRate, group: .flow, aggregate: .median),
    chart("engagement-by-media", "Video, Image or Text", "Median engagement rate for each format.", .comparisons, .barChart, .engagementRate, group: .media, aggregate: .median),
    chart("opening-length", "Opening Length", "Median reply rate for short and long first sentences.", .comparisons, .barChart, .replyRate, group: .opening, aggregate: .median),
    chart("translation-order", "Translation Order", "Median engagement rate by when a post was translated.", .comparisons, .barChart, .engagementRate, group: .translation, aggregate: .median),
    chart("audience-by-language", "Audience by Language", "Total audience in each language.", .comparisons, .barChart, .audience, group: .language),
    chart("best-days", "Best Days to Post", "Median engagement rate by the day a post went out.", .comparisons, .columnChart, .engagementRate, group: .weekday, aggregate: .median),

    table("top-posts", "Top Posts", "The posts that reached the most people.", .posts, .post, [.audience, .interactions, .engagementRate], width: 3),
    chart("most-discussed", "Most Discussed", "The posts with the most replies.", .posts, .barChart, .replies, group: .post, limit: 5),
    table("platform-table", "Platform Details", "Every key number for each platform.", .comparisons, .platform, [.posts, .audience, .interactions, .engagementRate], width: 4),
    table("flow-table", "Flow Details", "Every key number for each flow.", .comparisons, .flow, [.posts, .audience, .interactions, .engagementRate], width: 4),
  ]

  private static func stat(_ id: String, _ title: String, _ summary: String, _ metric: InsightQuery.Metric,
                           aggregate: InsightQuery.Aggregate = .total) -> InsightComponent {
    let element = AgentUIElement(type: .stat, props: [
      "value": InsightQuery(metric, aggregate: aggregate).json, "format": .string(metric.format),
      "detail": InsightQuery(metric, aggregate: aggregate, select: .change).json,
      "trend": InsightQuery(metric, group: .day, aggregate: aggregate).json,
    ])
    return .init(id: id, title: title, summary: summary, category: .numbers, width: 1, height: 1,
                 spec: AgentUISpec(root: "root", elements: ["root": element]))
  }

  private static func chart(_ id: String, _ title: String, _ summary: String, _ category: Category, _ type: AgentUIElementType,
                            _ metric: InsightQuery.Metric, group: InsightQuery.Group, aggregate: InsightQuery.Aggregate = .total,
                            trend: InsightQuery.Trend = .total, limit: Int? = nil, width: Int = 2) -> InsightComponent {
    let element = AgentUIElement(type: type, props: [
      "items": InsightQuery(metric, group: group, aggregate: aggregate, trend: trend, limit: limit).json,
      "format": .string(metric.format), "valueLabel": .string(metric.title),
    ])
    return .init(id: id, title: title, summary: summary, category: category, width: width, height: 2,
                 spec: AgentUISpec(root: "root", elements: ["root": element]))
  }

  private static func table(_ id: String, _ title: String, _ summary: String, _ category: Category, _ group: InsightQuery.Group,
                            _ metrics: [InsightQuery.Metric], width: Int) -> InsightComponent {
    var query = InsightQuery(.audience, group: group, limit: 10)
    // Ranked by the first metric, whichever order the columns are in.
    query.metrics = [.audience] + metrics.filter { $0 != .audience }
    let columns: [AgentUIValue] = [.object(["key": .string("label"), "label": .string(group.title)])] + metrics.map {
      .object(["key": .string($0.rawValue), "label": .string($0.title), "align": .string("trailing"), "format": .string($0.format)])
    }
    let element = AgentUIElement(type: .table, props: ["columns": .array(columns), "rows": query.json])
    return .init(id: id, title: title, summary: summary, category: category, width: width, height: 2,
                 spec: AgentUISpec(root: "root", elements: ["root": element]))
  }
}
