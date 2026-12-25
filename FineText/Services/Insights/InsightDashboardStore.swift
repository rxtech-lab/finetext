import Foundation
import Observation

/// A dashboard component: a JSON-render spec with live `$query` values, and the size it starts at.
struct InsightComponent: Codable, Hashable, Identifiable, Sendable {
  enum Category: String, Codable, CaseIterable, Sendable {
    case agent, numbers, trends, comparisons, posts

    var title: String {
      switch self {
      case .agent: "Created by Agent"
      case .numbers: "Numbers"
      case .trends: "Trends"
      case .comparisons: "Comparisons"
      case .posts: "Posts"
      }
    }
  }

  var id: String
  var title: String
  var summary: String
  var category: Category
  var width: Int
  var height: Int
  var spec: AgentUISpec

  struct Invalid: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  /// Agents can return any JSON. A saved component must draw, stay live and not load remote content.
  func validate() throws {
    guard !title.trimmed.isEmpty else { throw Invalid(message: "A component needs a title.") }
    try spec.validate()
    if let element = spec.elements.values.first(where: { [.image, .gallery].contains($0.type) || $0.type.isPresentation }) {
      throw Invalid(message: "\(element.type.rawValue) can't be used in a dashboard component.")
    }
    guard try !spec.insightQueries().isEmpty else {
      throw Invalid(message: "Use $query for the numbers, such as {\"$query\": {\"metric\": \"audience\"}}, so the component stays up to date.")
    }
  }
}

/// A component placed on the dashboard. Sizes are in grid columns and rows.
struct InsightWidget: Codable, Hashable, Identifiable, Sendable {
  var id = UUID()
  var component: InsightComponent
  var width: Int
  var height: Int

  init(_ component: InsightComponent, width: Int? = nil, height: Int? = nil) {
    self.component = component
    self.width = min(InsightGrid.columns, max(1, width ?? component.width))
    self.height = min(InsightGrid.maxHeight, max(1, height ?? component.height))
  }
}

/// Places widgets in order, each in the first space it fits.
struct InsightGrid: Equatable {
  static let columns = 4
  static let maxHeight = 4
  static let spacing: CGFloat = 14
  static let rowHeight: CGFloat = 138

  let width: CGFloat
  var columnCount: Int { width < 680 ? 2 : Self.columns }
  var columnWidth: CGFloat { max(0, (width - Self.spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount)) }

  func size(width span: Int, height: Int) -> CGSize {
    let span = CGFloat(min(columnCount, max(1, span))), rows = CGFloat(max(1, height))
    return CGSize(width: columnWidth * span + Self.spacing * (span - 1), height: Self.rowHeight * rows + Self.spacing * (rows - 1))
  }

  func frames(_ widgets: [InsightWidget]) -> [CGRect] {
    var taken: [[Bool]] = []
    return widgets.map { widget in
      let span = min(columnCount, max(1, widget.width)), rows = max(1, widget.height)
      var row = 0
      while true {
        while taken.count < row + rows { taken.append(Array(repeating: false, count: columnCount)) }
        if let column = (0...(columnCount - span)).first(where: { column in
          (row..<row + rows).allSatisfy { line in (column..<column + span).allSatisfy { !taken[line][$0] } }
        }) {
          for line in row..<row + rows { for cell in column..<column + span { taken[line][cell] = true } }
          return CGRect(origin: CGPoint(x: CGFloat(column) * (columnWidth + Self.spacing), y: CGFloat(row) * (Self.rowHeight + Self.spacing)),
                        size: size(width: span, height: rows))
        }
        row += 1
      }
    }
  }

  /// The order that puts a dragged widget closest to where it is held.
  func order(_ widgets: [InsightWidget], moving id: UUID, to origin: CGPoint) -> [InsightWidget] {
    guard let current = widgets.firstIndex(where: { $0.id == id }) else { return widgets }
    func distance(_ order: [InsightWidget], _ index: Int) -> CGFloat {
      let frame = frames(order)[index]
      return hypot(frame.minX - origin.x, frame.minY - origin.y)
    }
    var others = widgets
    let widget = others.remove(at: current)
    // Staying put wins a tie, so nothing moves without a reason.
    var best = widgets, shortest = distance(widgets, current) - 1
    for index in 0...others.count {
      var candidate = others
      candidate.insert(widget, at: index)
      let length = distance(candidate, index)
      if length < shortest { (best, shortest) = (candidate, length) }
    }
    return best
  }

  /// The size a widget snaps to while its corner is dragged.
  func span(for size: CGSize, from widget: InsightWidget) -> (width: Int, height: Int) {
    let columns = min(columnCount, max(1, Int(((size.width + Self.spacing) / (columnWidth + Self.spacing)).rounded())))
    let rows = min(Self.maxHeight, max(1, Int(((size.height + Self.spacing) / (Self.rowHeight + Self.spacing)).rounded())))
    // A narrow window shows at most two columns. Keep a wider size unless it was really changed.
    return (columns == min(columnCount, widget.width) ? widget.width : columns, rows)
  }
}

/// The dashboard's components, filters, and what the agent has made for it. Saved on this device.
@MainActor @Observable final class InsightDashboardStore {
  private(set) var widgets: [InsightWidget]
  /// Made by the agent. These wait here until the user adds them.
  private(set) var created: [InsightComponent]
  var scope: InsightScope { didSet { if scope != oldValue { save() } } }
  private var history: [[InsightWidget]] = []
  var canUndo: Bool { !history.isEmpty }

  private let defaults: UserDefaults
  private static let key = "insightDashboard"

  /// One damaged or newer component must not take the rest of the dashboard with it.
  private struct Lossy<Value: Codable>: Codable {
    let value: Value?
    init(_ value: Value) { self.value = value }
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    func encode(to encoder: Encoder) throws { try value?.encode(to: encoder) }
  }

  private struct Saved: Codable {
    var widgets: [Lossy<InsightWidget>]
    var created: [Lossy<InsightComponent>]
    var scope: InsightScope
  }

  init(defaults: UserDefaults = DefaultsKey.store) {
    self.defaults = defaults
    let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    widgets = saved?.widgets.compactMap(\.value) ?? InsightLayout.overview.widgets
    created = saved?.created.compactMap(\.value) ?? []
    scope = saved?.scope ?? InsightScope()
  }

  private func save() {
    let saved = Saved(widgets: widgets.map { Lossy($0) }, created: created.map { Lossy($0) }, scope: scope)
    if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
  }

  // MARK: Layout

  private func change(_ next: [InsightWidget], from before: [InsightWidget]? = nil) {
    let before = before ?? widgets
    if next != before { history = Array((history + [before]).suffix(30)) }
    widgets = next
    save()
  }

  func undo() {
    guard let previous = history.popLast() else { return }
    widgets = previous
    save()
  }

  @discardableResult
  func add(_ component: InsightComponent) -> InsightWidget {
    let widget = InsightWidget(component)
    change(widgets + [widget])
    return widget
  }

  func remove(_ id: UUID) { change(widgets.filter { $0.id != id }) }

  func resize(_ id: UUID, width: Int? = nil, height: Int? = nil) {
    change(widgets.map { $0.id == id ? resized($0, width, height) : $0 })
  }

  func move(_ id: UUID, by offset: Int) {
    guard let index = widgets.firstIndex(where: { $0.id == id }), widgets.indices.contains(index + offset) else { return }
    var next = widgets
    next.insert(next.remove(at: index), at: index + offset)
    change(next)
  }

  func apply(_ layout: InsightLayout, replacing: Bool) { change(replacing ? layout.widgets : widgets + layout.widgets) }

  /// While dragging, the layout follows the pointer. `finish` saves it as one step.
  func preview(_ next: [InsightWidget]) { if next != widgets { widgets = next } }

  func previewSize(_ id: UUID, _ size: (width: Int, height: Int)) { preview(widgets.map { $0.id == id ? resized($0, size.width, size.height) : $0 }) }

  func finish(from before: [InsightWidget]) { change(widgets, from: before) }

  private func resized(_ widget: InsightWidget, _ width: Int?, _ height: Int?) -> InsightWidget {
    var copy = widget
    copy.width = min(InsightGrid.columns, max(1, width ?? widget.width))
    copy.height = min(InsightGrid.maxHeight, max(1, height ?? widget.height))
    return copy
  }

  func contains(_ componentID: String) -> Bool { widgets.contains { $0.component.id == componentID } }

  // MARK: Created components

  func createdComponent(_ id: String) -> InsightComponent? { created.first { $0.id == id } }

  /// Saving over an existing component also updates it wherever the user placed it. Sizes they chose are kept.
  func saveCreated(_ component: InsightComponent) {
    if let index = created.firstIndex(where: { $0.id == component.id }) { created[index] = component } else { created.insert(component, at: 0) }
    func updated(_ widget: InsightWidget) -> InsightWidget {
      guard widget.component.id == component.id else { return widget }
      var copy = widget
      copy.component = component
      return copy
    }
    widgets = widgets.map(updated)
    history = history.map { $0.map(updated) }
    save()
  }

  /// Copies already on the dashboard stay.
  func deleteCreated(_ id: String) {
    created.removeAll { $0.id == id }
    save()
  }

  // MARK: Data

  @ObservationIgnored private var cache: (key: Int, data: InsightDataset)?

  /// Snapshots are stored as JSON. Decode them again only when a post or its measurements changed.
  func dataset(for posts: [PublishedPost]) -> InsightDataset {
    var hasher = Hasher()
    for post in posts {
      hasher.combine(post.id)
      hasher.combine(post.title)
      hasher.combine(post.caption)
      hasher.combine(post.workflowName)
      hasher.combine(post.publishedAt)
      hasher.combine(post.snapshots.count)
      hasher.combine(post.lastRefreshSucceededAt)
    }
    let key = hasher.finalize()
    if let cache, cache.key == key { return cache.data }
    let data = InsightDataset(posts)
    cache = (key, data)
    return data
  }
}
