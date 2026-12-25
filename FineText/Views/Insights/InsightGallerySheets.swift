import SwiftUI

/// Presets and the agent's components, shown with the user's own numbers.
struct AddInsightSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let data: InsightDataset
  let onAskAgent: () -> Void
  @State private var deleting: InsightComponent?

  var body: some View {
    let store = studio.insights
    let sample = data.posts.isEmpty
    NavigationStack {
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], alignment: .leading, spacing: 14) {
          Section {
            agentTile
            ForEach(store.created) { component in
              tile(component, sample: sample)
                .contextMenu { Button("Delete Component…", systemImage: "trash", role: .destructive) { deleting = component } }
            }
          } header: { header(.agent) }
          ForEach(InsightComponent.Category.allCases.filter { $0 != .agent }, id: \.self) { category in
            Section {
              ForEach(InsightComponent.presets.filter { $0.category == category }) { tile($0, sample: sample) }
            } header: { header(category) }
          }
        }
        .padding(20)
      }
      .safeAreaInset(edge: .top, spacing: 0) {
        if sample {
          Label("Previews use sample data until you publish a post.", systemImage: "info.circle")
            .font(.callout).foregroundStyle(.secondary).padding(10).frame(maxWidth: .infinity).background(.bar)
        }
      }
      .navigationTitle("Add Component")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
      .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                          titleVisibility: .visible, presenting: deleting) { component in
        Button("Delete Component", role: .destructive) {
          store.deleteCreated(component.id)
          studio.showOverlay("Component deleted", symbol: "trash")
        }
      } message: { _ in Text("Copies already on your dashboard stay there.") }
    }
    #if os(macOS)
    .frame(width: 880, height: 640)
    #endif
  }

  private func header(_ category: InsightComponent.Category) -> some View {
    Text(category.title).font(.headline).padding(.top, 8).accessibilityAddTraits(.isHeader)
  }

  private var agentTile: some View {
    Button {
      dismiss()
      onAskAgent()
    } label: {
      VStack(spacing: 8) {
        Image(systemName: "sparkles").font(.title2).foregroundStyle(.tint)
        Text("Create with Agent").font(.callout.weight(.semibold))
        Text("Describe what you want to track.").font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, minHeight: 200)
      .overlay(InsightCard.shape.strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
      .contentShape(InsightCard.shape)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("insights.createWithAgent")
  }

  private func tile(_ component: InsightComponent, sample: Bool) -> some View {
    let added = studio.insights.contains(component.id)
    return Button {
      studio.insights.add(component)
      studio.showOverlay("Added “\(component.title)”", symbol: "rectangle.badge.plus")
    } label: {
      VStack(alignment: .leading, spacing: 8) {
        InsightCard(component: component, data: sample ? .sample : data, scope: sample ? InsightScope() : studio.insights.scope)
          .frame(height: 158)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        HStack(alignment: .top) {
          Text(component.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
          Spacer(minLength: 8)
          Image(systemName: added ? "checkmark.circle.fill" : "plus.circle.fill").font(.title3)
            .foregroundStyle(added ? Color.secondary : .accentColor)
        }
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .help(added ? "Already on your dashboard. Click to add another." : "Add to dashboard")
    .accessibilityLabel("Add \(component.title)")
    .accessibilityValue(added ? "On your dashboard" : "")
    .accessibilityHint(component.summary)
    .accessibilityIdentifier("insights.add.\(component.id)")
  }
}

/// Ready-made dashboards. Nothing changes until the user chooses to replace or add.
struct InsightLayoutsSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  @State private var choice: InsightLayout?

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 16, alignment: .top)], spacing: 16) {
          ForEach(InsightLayout.all) { layout in
            Button { choice = layout } label: { row(layout) }
              .buttonStyle(.plain)
              .accessibilityIdentifier("insights.layout.\(layout.id)")
          }
        }
        .padding(20)
      }
      .navigationTitle("Choose a Layout")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .confirmationDialog("Use “\(choice?.title ?? "")”?", isPresented: Binding(get: { choice != nil }, set: { if !$0 { choice = nil } }),
                          titleVisibility: .visible, presenting: choice) { layout in
        Button("Replace Dashboard") { apply(layout, replacing: true) }
        Button("Add to Dashboard") { apply(layout, replacing: false) }
        Button("Cancel", role: .cancel) {}
      } message: { _ in Text("Replacing removes the components on your dashboard now. You can undo this.") }
    }
    #if os(macOS)
    .frame(width: 680, height: 600)
    #endif
  }

  private func apply(_ layout: InsightLayout, replacing: Bool) {
    studio.insights.apply(layout, replacing: replacing)
    studio.showOverlay(replacing ? "Now showing \(layout.title)" : "Added \(layout.title)", symbol: layout.symbol)
    dismiss()
  }

  private func row(_ layout: InsightLayout) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      thumbnail(layout)
      VStack(alignment: .leading, spacing: 3) {
        Label(layout.title, systemImage: layout.symbol).font(.headline)
        Text(layout.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(InsightCard.background, in: InsightCard.shape)
    .overlay(InsightCard.shape.strokeBorder(.separator.opacity(0.6)))
    .contentShape(InsightCard.shape)
  }

  private func thumbnail(_ layout: InsightLayout) -> some View {
    let frames = InsightGrid(width: 1000).frames(layout.widgets)
    let height = frames.map(\.maxY).max() ?? 1
    return Canvas { context, size in
      let scale = min(size.width / 1000, size.height / height)
      for (frame, widget) in zip(frames, layout.widgets) {
        let rect = CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale)
        context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(.accentColor.opacity(widget.component.category == .numbers ? 0.45 : 0.18)))
      }
    }
    .frame(height: 130)
    .accessibilityHidden(true)
  }
}

extension InsightDataset {
  /// Only for previews in an empty workspace, which say so.
  static let sample: InsightDataset = {
    let platforms: [PublishingPlatform] = [.x, .linkedin, .youtube, .threads]
    let flows = ["Product Launch", "Weekly Update", "Short Video"]
    return InsightDataset(posts: (0..<16).map { index in
      let published = Date.now.addingTimeInterval(-Double(index) * 1.7 * 86400 - 3600)
      let reach = Double(900 + (index * 733) % 2600)
      let steps: [(hours: Double, share: Double)] = [(1, 0.2), (24, 0.6), (72, 0.9), (120, 1)]
      return Post(id: UUID(), title: "Sample post \(index + 1)", platform: platforms[index % 4], account: "@sample", flow: flows[index % 3],
        language: index % 3 == 0 ? "Japanese" : "English", media: ["Image", "Video", "Text"][index % 3], openingWords: index % 2 == 0 ? 8 : 18,
        translation: index % 3 == 0 ? "Translated first" : "Original language", publishedAt: published,
        observations: steps.compactMap { step in
          let date = published.addingTimeInterval(step.hours * 3600), total = reach * step.share
          guard date <= .now else { return nil }
          return Observation(date: date, metrics: ["impressions": Int(total), "likes": Int(total * (0.03 + Double(index % 5) * 0.006)),
                                                   "replies": Int(total * (0.004 + Double(index % 4) * 0.002)), "reposts": Int(total * 0.006)])
        })
    })
  }()
}
