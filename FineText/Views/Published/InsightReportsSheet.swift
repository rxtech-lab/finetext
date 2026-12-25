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
    #if os(macOS)
    VStack(spacing: 0) {
      macToolbar
      Divider()
      Group {
        switch path.last {
        case nil:
          reportsList
        case .report(let id):
          if let report = reports.first(where: { $0.id == id }) {
            if report.subject != nil { postReport(report) } else { detail(report) }
          } else {
            ContentUnavailableView("Report no longer available", systemImage: "doc")
          }
        case .posts(let id, let excluded):
          if let report = reports.first(where: { $0.id == id }) {
            evidence(report, excluded: excluded)
          } else {
            ContentUnavailableView("Report no longer available", systemImage: "doc")
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(width: 660, height: 620)
    .overlay(alignment: .bottom) {
      if let overlay = studio.actionOverlay { ActionStatusOverlayView(overlay: overlay).padding() }
    }
    #else
    NavigationStack(path: $path) {
      reportsList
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
      .navigationBarTitleDisplayMode(.inline)
    }
    .modifier(StatusOverlay())
    #endif
  }

  #if os(macOS)
  private var macToolbar: some View {
    let activeReport: InsightReport? = if case .report(let id) = path.last {
      reports.first { $0.id == id }
    } else {
      nil
    }
    let isStreaming = activeReport.map(streamingPhase(for:)) != nil
    let title: String = switch path.last {
    case nil: "Reports"
    case .report(let id): reports.first { $0.id == id }?.question ?? "Report"
    case .posts(_, let excluded): excluded ? "Excluded Posts" : "Supporting Posts"
    }
    return HStack(spacing: 10) {
      if !path.isEmpty {
        Button {
          path.removeLast()
        } label: {
          Label("Back", systemImage: "chevron.left")
        }
        .buttonStyle(.bordered)
      }
      Text(title)
        .font(.headline)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer()
      if let activeReport, !isStreaming {
        ReportPDFExportButton(report: activeReport)
          .buttonStyle(.bordered)
      }
      Button("Done") { dismiss() }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.cancelAction)
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
  }
  #endif

  private var reportsList: some View {
    List(reports) { report in
      #if os(macOS)
      Button {
        path.append(.report(report.id))
      } label: {
        reportRow(report)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      #else
      NavigationLink(value: Page.report(report.id)) {
        reportRow(report)
      }
      #endif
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
  }

  private func reportRow(_ report: InsightReport) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if report.isDraftReport { Label("Draft Report", systemImage: "doc.text.magnifyingglass").font(.caption).foregroundStyle(.secondary) }
      Text(report.question).font(.headline)
      Text(report.dashboard?.answer ?? report.findingHeadline).foregroundStyle(.secondary).lineLimit(2)
      Text(report.lastWrittenAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
    }
    .padding(.vertical, 4)
  }

  private func streamingPhase(for report: InsightReport) -> PostReportStore.Phase? {
    report.subject.flatMap { subject -> PostReportStore.Phase? in
      guard reports.first(where: { $0.subject == subject })?.id == report.id else { return nil }
      return studio.postReports.phase(subject)
    }
  }

  private func postReport(_ report: InsightReport) -> some View {
    let streaming = streamingPhase(for: report)
    return ScrollView {
      Group {
        if let subject = report.subject, let phase = streaming {
          StreamingReport(subject: subject, phase: phase, updating: true, posts: studio.publishedPosts.filter(subject.includes))
        } else {
          InsightReportBody(report: report, onImprove: { onImprove(report) })
        }
      }
      .padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    #if !os(macOS)
    .navigationTitle(report.question)
    .toolbar {
      if streaming == nil {
        ToolbarItem(placement: .topBarTrailing) {
          ReportPDFExportButton(report: report)
            .labelStyle(.titleAndIcon)
        }
      }
    }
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
        #if os(macOS)
        Button("Supporting Posts (\(report.supportingPostIDs.count))") {
          path.append(.posts(report.id, excluded: false))
        }
        if report.excludedPostCount > 0 {
          Button("Excluded Posts (\(report.excludedPostCount))") {
            path.append(.posts(report.id, excluded: true))
          }
        }
        #else
        NavigationLink("Supporting Posts (\(report.supportingPostIDs.count))", value: Page.posts(report.id, excluded: false))
        if report.excludedPostCount > 0 {
          NavigationLink("Excluded Posts (\(report.excludedPostCount))", value: Page.posts(report.id, excluded: true))
        }
        #endif
      } footer: { Text(report.caveatText).foregroundStyle(.secondary) }
      if report.hasSuggestedRevision { suggestion(report) }
    }
    .formStyle(.grouped)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    #if !os(macOS)
    .navigationTitle(report.question)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        ReportPDFExportButton(report: report)
          .labelStyle(.titleAndIcon)
      }
    }
    #endif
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
