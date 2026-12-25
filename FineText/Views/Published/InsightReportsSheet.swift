import SwiftUI

/// Every saved report: those about one post, and comparisons the agent made. Comparisons keep their evidence and any suggested flow change.
struct InsightReportsSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let reports: [InsightReport]
  let onImprove: (InsightReport) -> Void

  private enum Page: Hashable {
    case report(UUID)
    case posts(UUID, excluded: Bool)
  }
  @State private var path: [Page] = []

  var body: some View {
    NavigationStack(path: $path) {
      List(reports) { report in
        NavigationLink(value: Page.report(report.id)) {
          VStack(alignment: .leading, spacing: 4) {
            if report.isDraftReport { Label("Draft Report", systemImage: "doc.text.magnifyingglass").font(.caption).foregroundStyle(.secondary) }
            Text(report.question).font(.headline)
            Text(report.dashboard?.answer ?? report.findingHeadline).foregroundStyle(.secondary).lineLimit(2)
            Text(report.lastWrittenAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
          }
          .padding(.vertical, 4)
        }
      }
      .overlay {
        if reports.isEmpty {
          ContentUnavailableView {
            Label("No Reports Yet", systemImage: "doc.text.magnifyingglass")
          } description: {
            Text("Choose a post in Published and write its report.")
          }
        }
      }
      .navigationTitle("Reports")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
      }
      .navigationDestination(for: Page.self) { page in
        switch page {
        case .report(let id):
          if let report = reports.first(where: { $0.id == id }) {
            if report.subject != nil { postReport(report) } else { detail(report) }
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

  private func postReport(_ report: InsightReport) -> some View {
    ScrollView {
      Group {
        if let subject = report.subject, let phase = studio.postReports.phase(subject),
           reports.first(where: { $0.subject == subject })?.id == report.id {
          StreamingReport(subject: subject, phase: phase, updating: true, posts: studio.publishedPosts.filter(subject.includes))
        } else {
          InsightReportBody(report: report, onImprove: { onImprove(report) })
        }
      }
      .padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }
    .navigationTitle(report.question)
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
