import CoreGraphics
import Foundation
import SwiftData

extension StudioWorkflowTests {
  @MainActor static func verifyInsightDashboard(posts: [PublishedPost]) throws {
    // Queries over the demo posts
    let data = InsightDataset(posts), scope = InsightScope(days: 30)
    let audience = data.run(InsightQuery(.audience), scope: scope)
    precondition(audience.postCount == posts.count { !$0.platform.isEmail } && audience.measuredCount < audience.postCount)
    let platforms = data.run(InsightQuery(.audience, group: .platform), scope: scope)
    precondition(Set(platforms.items.map(\.label)) == ["X", "YouTube", "Medium"], "Unmeasured platforms are left out, not shown as zero")
    precondition(platforms.items.compactMap { $0.values[0] }.reduce(0, +) == audience.value)
    precondition(platforms.items.map { $0.values[0]! } == platforms.items.map { $0.values[0]! }.sorted(by: >))
    var filtered = scope
    filtered.platform = .youtube
    precondition(data.run(InsightQuery(.audience), scope: filtered).value == 12400)
    let trend = data.run(InsightQuery(.audience, group: .day), scope: scope)
    precondition(trend.items.last?.values[0] == audience.value, "The trend ends at the total")
    let known = trend.items.compactMap { $0.values[0] }
    precondition(known == known.sorted(), "A running total never falls")
    let gains = data.run(InsightQuery(.audience, group: .day, trend: .gain), scope: scope).items.compactMap { $0.values[0] }
    precondition(abs(gains.reduce(0, +) - audience.value!) < 0.5)
    let openings = data.run(InsightQuery(.replyRate, group: .opening, aggregate: .median), scope: scope).items
    precondition(openings.map(\.label) == ["Up to 12 words", "Over 12 words"] && openings[0].values[0]! > openings[1].values[0]!)

    // Agent JSON: accepted, live, and rejected with a reason
    func component(_ json: String) throws -> InsightComponent {
      .init(id: "test", title: "Test", summary: "", category: .agent, width: 2, height: 2,
            spec: try JSONDecoder().decode(AgentUISpec.self, from: Data(json.utf8)))
    }
    let made = try component(#"{"root":"r","elements":{"r":{"type":"Stack","children":["s","t"]},"s":{"type":"Stat","props":{"label":"X","value":{"$query":{"metric":"audience","platform":"x"}},"detail":{"$query":{"metric":"audience"}}}},"t":{"type":"Table","props":{"columns":[{"key":"label"},{"key":"likes"}],"rows":{"$query":{"metrics":["likes","replies"],"group":"post","limit":3}}}}}}"#)
    try made.validate()
    let filled = made.spec.filled(with: data, scope: scope)
    precondition(!filled.isEmpty && !filled.spec.hasInsightQueries && made.spec.hasInsightQueries)
    precondition(filled.spec.elements["s"]?.props["value"]?.numberValue == platforms.items.first { $0.label == "X" }?.values[0])
    precondition(filled.spec.elements["s"]?.props["detail"]?.stringValue != nil)
    precondition(filled.spec.elements["t"]?.props["rows"]?.arrayValue?.count == 3)
    precondition(made.spec.filled(with: InsightDataset(posts: []), scope: scope).isEmpty)
    for bad in [
      #"{"root":"r","elements":{"r":{"type":"Stat","props":{"value":42}}}}"#,
      #"{"root":"r","elements":{"r":{"type":"Stat","props":{"value":{"$query":{"metric":"followers"}}}}}}"#,
      #"{"root":"r","elements":{"r":{"type":"Stat","props":{"value":{"$query":{"metric":"audience","where":"x"}}}}}}"#,
      #"{"root":"r","elements":{"r":{"type":"Stack","children":["i","s"]},"i":{"type":"Image","props":{"url":"https://example.com/a.png"}},"s":{"type":"Stat","props":{"value":{"$query":{"metric":"audience"}}}}}}"#,
    ] {
      do {
        try component(bad).validate()
        preconditionFailure("Invalid component accepted: \(bad)")
      } catch { precondition(!error.localizedDescription.isEmpty) }
    }

    // Presets
    precondition(Set(InsightComponent.presets.map(\.id)).count == InsightComponent.presets.count)
    for preset in InsightComponent.presets {
      try preset.validate()
      precondition(!preset.spec.filled(with: data, scope: scope).isEmpty, "\(preset.id) shows nothing for the demo posts")
      for query in try preset.spec.insightQueries() {
        let reread = try InsightQuery(query.json[InsightQuery.marker]!)
        precondition(reread == query)
      }
    }

    // Grid: no overlaps at either width, and dragging puts a card where it is held
    for width: CGFloat in [360, 900] {
      let grid = InsightGrid(width: width)
      for layout in InsightLayout.all {
        let frames = grid.frames(layout.widgets)
        for (index, frame) in frames.enumerated() {
          precondition(frame.minX >= 0 && frame.maxX <= width + 0.5)
          precondition(frames[..<index].allSatisfy { !$0.insetBy(dx: 1, dy: 1).intersects(frame) })
        }
        let last = layout.widgets.last!
        let moved = grid.order(layout.widgets, moving: last.id, to: .zero)
        precondition(moved.first?.id == last.id && Set(moved.map(\.id)) == Set(layout.widgets.map(\.id)))
        precondition(grid.order(moved, moving: last.id, to: .zero) == moved, "A held card stays put")
      }
    }
    let wide = InsightGrid(width: 900), narrow = InsightGrid(width: 360)
    let table = InsightWidget(InsightComponent.presets.first { $0.id == "top-posts" }!)
    precondition(wide.span(for: wide.size(width: 2, height: 3), from: table) == (2, 3))
    precondition(narrow.span(for: narrow.size(width: 2, height: 2), from: table) == (3, 2), "A narrow window keeps a wider size")

    // Saved layout, undo and the agent's components
    let suite = "finetext-insights-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = InsightDashboardStore(defaults: defaults)
    precondition(store.widgets.map(\.component.id) == InsightLayout.overview.widgets.map(\.component.id))
    let first = store.widgets[0]
    store.resize(first.id, width: 9, height: 2)
    store.move(first.id, by: 1)
    precondition(store.widgets[1].width == 4 && store.widgets[1].height == 2)
    var agent = made
    agent.id = UUID().uuidString
    store.saveCreated(agent)
    precondition(!store.contains(agent.id), "The agent prepares a component. The user adds it")
    let added = store.add(agent)
    store.resize(added.id, width: 1)
    agent.title = "Renamed"
    store.saveCreated(agent)
    store.scope.days = 7
    let reopened = InsightDashboardStore(defaults: defaults)
    precondition(reopened.widgets == store.widgets && reopened.scope.days == 7 && reopened.created == [agent])
    precondition(reopened.widgets.last?.component.title == "Renamed" && reopened.widgets.last?.width == 1)
    let count = store.widgets.count
    store.apply(InsightLayout.all[1], replacing: true)
    precondition(store.widgets == InsightLayout.all[1].widgets)
    store.undo()
    precondition(store.widgets.count == count)
    store.deleteCreated(agent.id)
    precondition(store.created.isEmpty && store.contains(agent.id))

    // A component from a newer version is skipped, and the rest still open
    var json = try JSONSerialization.jsonObject(with: defaults.data(forKey: "insightDashboard")!) as! [String: Any]
    var widgets = json["widgets"] as! [[String: Any]]
    widgets[0]["component"] = ["id": "future"]
    json["widgets"] = widgets
    defaults.set(try JSONSerialization.data(withJSONObject: json), forKey: "insightDashboard")
    precondition(InsightDashboardStore(defaults: defaults).widgets.count == count - 1)
    print("PASS: live insight queries, agent components, presets, grid, saved dashboard and undo")
  }
}
