import SwiftUI

/// One dashboard component, drawn from its JSON with the current numbers.
struct InsightCard: View {
  let component: InsightComponent
  let data: InsightDataset
  let scope: InsightScope
  /// Nil in previews, where the card itself is the button.
  var onOpen: (() -> Void)?
  /// Room the title leaves for the controls shown while customizing.
  var controlsWidth: CGFloat = 0

  var body: some View {
    let filled = component.spec.filled(with: data, scope: scope)
    VStack(alignment: .leading, spacing: 8) {
      if let onOpen {
        Button(action: onOpen) { header }
          .buttonStyle(.plain)
          .help(component.summary)
          .accessibilityHint("Shows the details")
      } else {
        header
      }
      if filled.isEmpty {
        Text("No data yet").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ViewThatFits(in: .vertical) {
          AgentJSONUIView(spec: filled.spec)
          ScrollView { AgentJSONUIView(spec: filled.spec).environment(\.agentUIFillsCard, false) }
        }
        .environment(\.agentUIFillsCard, true)
        .environment(\.agentUIInCard, true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(InsightCard.background, in: InsightCard.shape)
    .overlay(InsightCard.shape.strokeBorder(.separator.opacity(0.6)))
    .clipShape(InsightCard.shape)
  }

  private var header: some View {
    HStack(spacing: 6) {
      Text(component.title).font(.callout.weight(.medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
      Spacer(minLength: 0)
      if onOpen != nil {
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
      }
    }
    .padding(.trailing, controlsWidth)
    .contentShape(.rect)
  }

  static let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
  #if os(macOS)
  static let background = Color(nsColor: .controlBackgroundColor)
  #else
  static let background = Color(uiColor: .secondarySystemGroupedBackground)
  #endif
}

/// The full component, with every value behind it in a table.
struct InsightDetailSheet: View {
  @Environment(\.dismiss) private var dismiss
  let component: InsightComponent
  let data: InsightDataset
  let scope: InsightScope
  let onAskAgent: () -> Void

  private var queries: [InsightQuery] {
    var seen = Set<InsightQuery>()
    return ((try? component.spec.insightQueries()) ?? []).filter { $0.group != nil }.map { query in
      var query = query
      query.select = .rows
      query.limit = InsightQuery.maxItems
      return query
    }.filter { seen.insert($0).inserted }
  }

  var body: some View {
    let selected = data.posts(in: scope), measured = selected.count { !$0.observations.isEmpty }
    let filled = component.spec.filled(with: data, scope: scope)
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          Text(component.summary).foregroundStyle(.secondary)
          if filled.isEmpty {
            ContentUnavailableView("No Data Yet", systemImage: "chart.bar.xaxis", description: Text("Numbers appear once your posts have been measured."))
          } else {
            AgentJSONUIView(spec: filled.spec)
            ForEach(Array(queries.enumerated()), id: \.offset) { _, query in
              AgentJSONUIView(spec: table(query).filled(with: data, scope: scope).spec)
            }
          }
          Text("\(InsightScope.periodTitle(scope.days)) · \(scope.platform?.displayName ?? "All platforms") · \(measured) of \(selected.count) posts measured. Posts without measurements aren’t counted.")
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .navigationTitle(component.title)
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        ToolbarItem(placement: .primaryAction) {
          Button("Change with Agent…", systemImage: "sparkles") {
            dismiss()
            onAskAgent()
          }
        }
      }
    }
    #if os(macOS)
    .frame(width: 720, height: 620)
    #endif
  }

  private func table(_ query: InsightQuery) -> AgentUISpec {
    func column(_ key: String, _ label: String, _ format: String? = nil) -> AgentUIValue {
      .object(["key": .string(key), "label": .string(label), "align": .string(format == nil ? "leading" : "trailing"), "format": .string(format ?? "text")])
    }
    var columns = [column("label", query.group?.title ?? "")] + query.metrics.map { column($0.rawValue, $0.title, $0.format) }
    if query.group != .post && !query.metrics.contains(.posts) { columns.append(column("posts", "Posts", "number")) }
    return AgentUISpec(root: "table", elements: ["table": AgentUIElement(type: .table, props: ["columns": .array(columns), "rows": query.json])])
  }
}
