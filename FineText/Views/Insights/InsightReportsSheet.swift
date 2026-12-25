import SwiftUI

/// Saved comparisons, including those from earlier Insights chats. Each keeps its evidence and any suggested flow change.
struct InsightReportsSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let reports: [InsightReport]

  private enum Page: Hashable {
    case new
    case report(UUID)
    case posts(UUID, excluded: Bool)
  }
  @State private var path: [Page] = []

  var body: some View {
    NavigationStack(path: $path) {
      List(reports) { report in
        NavigationLink(value: Page.report(report.id)) {
          VStack(alignment: .leading, spacing: 4) {
            Text(report.question).font(.headline)
            Text(report.dashboard?.answer ?? report.findingHeadline).foregroundStyle(.secondary).lineLimit(2)
            Text(report.createdAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
          }
          .padding(.vertical, 4)
        }
      }
      .overlay {
        if reports.isEmpty {
          ContentUnavailableView {
            Label("No Reports Yet", systemImage: "doc.text.magnifyingglass")
          } description: {
            Text("Compare posts at the same age, on this device. The agent can also make reports for you.")
          } actions: { Button("New Report") { path = [.new] }.buttonStyle(.borderedProminent) }
        }
      }
      .navigationTitle("Reports")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        ToolbarItem(placement: .primaryAction) { Button("New Report", systemImage: "plus") { path = [.new] } }
      }
      .navigationDestination(for: Page.self) { page in
        switch page {
        case .new: NewInsightReport { path = [.report($0)] }
        case .report(let id):
          if let report = reports.first(where: { $0.id == id }) {
            detail(report)
          } else {
            ContentUnavailableView("Report no longer available", systemImage: "doc")
          }
        case .posts(let id, let excluded):
          if let report = reports.first(where: { $0.id == id }) { evidence(report, excluded: excluded) }
        }
      }
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
    }
    #if os(macOS)
    .frame(width: 640, height: 600)
    #endif
  }

  private func detail(_ report: InsightReport) -> some View {
    Form {
      Section {
        Text(report.dashboard?.answer ?? report.findingHeadline).font(.headline).textSelection(.enabled)
        Text(report.findingDetails).foregroundStyle(.secondary)
      } header: { Text(report.scopeSummary) }
      Section(report.comparisons.first?.metricLabel ?? "Comparison") {
        ForEach(report.comparisons) { group in
          LabeledContent {
            Text(group.postCount > 0 ? group.formattedValue : "—").monospacedDigit()
          } label: {
            Text(group.groupName)
            Text("\(group.postCount) posts")
          }
        }
      }
      Section {
        NavigationLink("Supporting Posts (\(report.supportingPostIDs.count))", value: Page.posts(report.id, excluded: false))
        if report.excludedPostCount > 0 {
          NavigationLink("Excluded Posts (\(report.excludedPostCount))", value: Page.posts(report.id, excluded: true))
        }
      } footer: { Text(report.caveatText).foregroundStyle(.secondary) }
      if report.hasSuggestedRevision { suggestion(report) }
    }
    .formStyle(.grouped)
    .navigationTitle(report.question)
  }

  private func suggestion(_ report: InsightReport) -> some View {
    let flow = studio.activeWorkflows.first { $0.id == report.suggestedWorkflowID }
    return Section {
      if let step = report.suggestedStepTitle { LabeledContent("Step", value: step) }
      if let old = report.oldInstruction, !old.isEmpty { LabeledContent("Now", value: old) }
      if let new = report.newInstruction { LabeledContent("Suggested", value: new) }
      if let applied = report.appliedVersionNumber {
        Label("Saved as version \(applied)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
      } else {
        Button("Save as New Flow Version") {
          guard let flow, let version = InsightsAgentService(context: studio.context).applySuggestedRevision(report: report, to: flow) else { return }
          studio.reloadAll()
          studio.showOverlay("Saved \(flow.name) v\(version.versionNumber)", symbol: "checkmark.circle")
        }
        .disabled(flow == nil)
      }
    } header: { Text("Suggested change to \(report.suggestedWorkflowName ?? "flow")") }
    footer: { Text("Earlier versions of the flow are kept.") }
  }

  private func evidence(_ report: InsightReport, excluded: Bool) -> some View {
    let ids = Set(excluded ? report.excludedPostIDs : report.supportingPostIDs)
    return List {
      Section {
        ForEach(studio.publishedPosts.filter { ids.contains($0.id) }) { post in
          VStack(alignment: .leading, spacing: 4) {
            Text(post.title).font(.headline)
            Text(post.caption).foregroundStyle(.secondary).lineLimit(2)
            Text("\(post.platform.displayName) · \(post.openingSentenceWordCount) opening words · \(post.analyticsState.displayName)")
              .font(.caption).foregroundStyle(.secondary)
          }
          .padding(.vertical, 3)
        }
      } footer: {
        if excluded { Text(report.exclusionReasons.map { "\($0.count) \($0.reason)" }.joined(separator: " · ")) }
      }
    }
    .navigationTitle(excluded ? "Excluded Posts" : "Supporting Posts")
  }
}

private struct NewInsightReport: View {
  @Environment(StudioController.self) private var studio
  let onCreate: (UUID) -> Void
  @State private var question = "Do shorter openings get more replies?"
  @State private var platform: PublishingPlatform?
  @State private var days = 30
  @State private var working = false

  private static let examples = ["Do shorter openings get more replies?", "Which flow gets the most engagement?",
                                 "Compare video and image posts", "Does translation order matter?"]

  var body: some View {
    let posts = studio.publishedPosts
    Form {
      Section {
        Picker("Compare", selection: $question) {
          ForEach(Self.examples, id: \.self) { Text($0).tag($0) }
        }
        Picker("Platform", selection: $platform) {
          Text("All platforms").tag(nil as PublishingPlatform?)
          ForEach(PublishingPlatform.socialPlatforms, id: \.self) { Text($0.displayName).tag(Optional($0)) }
        }
        Picker("Period", selection: $days) {
          ForEach(InsightScope.periods, id: \.self) { Text(InsightScope.periodTitle($0)).tag($0) }
        }
      } footer: {
        Text(posts.isEmpty ? "Publish a post or add a link in Published first." : "Posts are compared 24 hours after publishing. Nothing leaves this device. For other questions, ask the agent.")
      }
    }
    .formStyle(.grouped)
    .navigationTitle("New Report")
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Create") { working = true }.disabled(working || posts.isEmpty)
      }
    }
    .task(id: working) {
      guard working else { return }
      let report = await InsightsAgentService(context: studio.context).analyze(
        question: question, posts: posts, workflows: studio.activeWorkflows, platformFilter: platform, daysWindow: days)
      studio.reloadAll()
      studio.showOverlay("Report ready", symbol: "checkmark.circle")
      working = false
      onCreate(report.id)
    }
  }
}
