import SwiftData
import SwiftUI

/// Present a draft separately so the tracking page always stays on the selected post.
struct DraftReportButton: View {
  @Environment(StudioController.self) private var studio
  let draftID: UUID
  let onSettings: () -> Void
  @State private var showing = false
  @State private var settings = false
  @State private var handoff: InsightReport?
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Button("Draft Report", systemImage: "doc.text.magnifyingglass") { showing = true }
      .accessibilityIdentifier("published.draftReport")
      .sensoryFeedback(.selection, trigger: showing)
      .sheet(isPresented: $showing, onDismiss: {
        if settings { settings = false; onSettings() }
        if let handoff { studio.improveFlow(from: handoff, openWindow: openWindow); self.handoff = nil }
      }) {
        DraftReportSheet(
          draftID: draftID,
          onImprove: { handoff = $0; showing = false },
          onSettings: { settings = true; showing = false },
          onDone: { showing = false }
        )
      }
  }
}

/// Hosts `@Query` inside the sheet's SwiftData environment (macOS toolbar items don't reliably drive `@Query`).
private struct DraftReportSheet: View {
  @Environment(StudioController.self) private var studio
  @Query(sort: \InsightReport.createdAt, order: .reverse) private var reports: [InsightReport]
  let draftID: UUID
  let onImprove: (InsightReport) -> Void
  let onSettings: () -> Void
  let onDone: () -> Void

  var body: some View {
    let subject = ReportSubject.draft(draftID)
    let report = reports.first { $0.subject == subject }
    let phase = studio.postReports.phase(subject)
    let draftTitle = studio.drafts.first { $0.id == draftID }?.displayTitle
    #if os(macOS)
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Text("Draft Report")
          .font(.headline)
        Spacer()
        if let report, phase == nil {
          ReportPDFExportButton(report: report, titleOverride: draftTitle)
            .buttonStyle(.bordered)
        }
        Button("Done", action: onDone)
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
      Divider()
      ScrollView {
        PostReportSection(subject: subject, onImprove: onImprove, onSettings: onSettings)
          .padding(20)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(width: 660, height: 680)
    .overlay(alignment: .bottom) {
      if let overlay = studio.actionOverlay { ActionStatusOverlayView(overlay: overlay).padding() }
    }
    #else
    NavigationStack {
      ScrollView {
        PostReportSection(subject: subject, onImprove: onImprove, onSettings: onSettings)
          .padding(20)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("Draft Report")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if let report, phase == nil {
          ToolbarItem(placement: .primaryAction) {
            ReportPDFExportButton(report: report, titleOverride: draftTitle)
              .labelStyle(.titleAndIcon)
          }
        }
        ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) }
      }
    }
    .modifier(StatusOverlay())
    #endif
  }
}

struct PostReportSection: View {
  @Environment(StudioController.self) private var studio
  @Query(sort: \InsightReport.createdAt, order: .reverse) private var reports: [InsightReport]
  @Environment(\.openWindow) private var openWindow
  let subject: ReportSubject
  var onImprove: ((InsightReport) -> Void)?
  let onSettings: () -> Void
  @State private var showsAll = false
  @State private var handoff: InsightReport?

  var body: some View {
    let report = reports.first { $0.subject == subject }
    let phase = studio.postReports.phase(subject)
    let posts = studio.publishedPosts.filter(subject.includes)
    let measured = posts.contains { $0.snapshots.contains { !$0.isGap && !$0.isProcessing } }
    VStack(alignment: .leading, spacing: 14) {
      if case .draft(let id) = subject {
        Text(studio.drafts.first { $0.id == id }?.displayTitle ?? report?.question ?? posts.first?.title ?? "Draft")
          .font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
        HStack {
          Text(posts.count == 1 ? "1 post · All time" : "\(posts.count) posts · All time").foregroundStyle(.secondary)
          Spacer()
          if report != nil && phase == nil { writeButton("Update Report", measured: measured).buttonStyle(.bordered) }
        }
      } else {
        HStack(spacing: 8) {
          Text("Report").font(.headline)
          Spacer(minLength: 4)
          if reports.contains(where: { $0.id != report?.id }) {
            Button("All Reports") { showsAll = true }.buttonStyle(.borderless)
          }
          if let report, phase == nil {
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 8) {
                ReportPDFExportButton(report: report).buttonStyle(.bordered)
                writeButton("Update Report", measured: measured).buttonStyle(.bordered)
              }
              HStack(spacing: 6) {
                ReportPDFExportButton(report: report, compact: true).buttonStyle(.bordered)
                writeButton("Update Report", measured: measured).buttonStyle(.bordered)
              }
            }
          }
        }
      }
      if let phase {
        StreamingReport(subject: subject, phase: phase, updating: report != nil, posts: posts)
      } else if let report {
        InsightReportBody(report: report, onImprove: {
          if let onImprove { onImprove(report) } else { studio.improveFlow(from: report, openWindow: openWindow) }
        })
      } else {
        if !measured {
          Text("Refresh a post or record a count to start this report.").foregroundStyle(.secondary)
        } else if case .draft = subject {
          Text("See what worked across this draft’s posts, what held them back, and what to change in the flow.").foregroundStyle(.secondary)
        } else {
          Text("See what worked and what to change. New numbers update this report.").foregroundStyle(.secondary)
        }
        writeButton("Write Report", measured: measured).labelStyle(.titleOnly).buttonStyle(.borderedProminent)
      }
    }
    #if os(macOS)
    .padding(16)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
    #endif
    .frame(maxWidth: .infinity, alignment: .leading)
    .sheet(isPresented: $showsAll, onDismiss: {
      if let handoff { studio.improveFlow(from: handoff, openWindow: openWindow); self.handoff = nil }
    }) {
      InsightReportsSheet(reports: reports.sorted { $0.lastWrittenAt > $1.lastWrittenAt }) {
        handoff = $0
        showsAll = false
      }
    }
    .sensoryFeedback(.selection, trigger: showsAll)
  }

  @ViewBuilder private func writeButton(_ title: String, measured: Bool) -> some View {
    if let author = studio.reportAuthor {
      Button(title, systemImage: "sparkles") {
        Haptics.tap()
        studio.writeReports([subject], asked: true)
      }
      .disabled(!measured)
      .help("Written by \(author.name)")
      .accessibilityIdentifier("published.writeReport")
    } else {
      Button("Choose a Report Agent…", systemImage: "gearshape", action: onSettings)
        .accessibilityIdentifier("published.chooseReportAgent")
    }
  }
}

/// Shared by the draft sheet, the post detail and All Reports. Only the final validated
/// report is persisted, so cancelling an update immediately restores the saved version.
struct StreamingReport: View {
  @Environment(StudioController.self) private var studio
  let subject: ReportSubject
  let phase: PostReportStore.Phase
  let updating: Bool
  let posts: [PublishedPost]

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        ProgressView().controlSize(.small)
        VStack(alignment: .leading, spacing: 2) {
          Text(phase == .waiting ? "Waiting for the report agent…" : updating ? "Updating report…" : "Writing a new report…")
          if case .writing = phase, studio.postReports.receivedCharacters > 0 {
            Text("\(studio.postReports.receivedCharacters) characters received")
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
        }
        Spacer()
        Button("Cancel") {
          Haptics.tap()
          studio.postReports.cancel(subject)
        }
        .buttonStyle(.bordered)
      }
      .accessibilityIdentifier("published.reportProgress")

      if case .writing(let draft?) = phase {
        PostReportContent(content: draft)
          .animation(.smooth(duration: 0.2), value: draft.spec?.elements.count)
      } else {
        // Show real evidence even when a provider hasn't sent its first text yet.
        VStack(alignment: .leading, spacing: 8) {
          Text("Latest measurements").font(.headline)
          ForEach(posts.prefix(5)) { post in
            LabeledContent {
              if post.platform == .medium {
                let resolved = post.resolvedMediumStats()
                if let key = MediumStatsResolver.supportedKeys.first(where: { resolved.value(for: $0) != nil }),
                   let val = resolved.value(for: key) {
                  Text("\(val.formatted()) \(key.displayName(for: .medium).lowercased())").monospacedDigit()
                } else {
                  Text("No data yet")
                }
              } else {
                let latest = post.sortedSnapshots.last { !$0.isGap && !$0.isProcessing }
                if let latest, let key = (MetricKey.nativeKeys(for: post.platform) + [.views]).first(where: { latest.value(for: $0) != nil }) {
                  Text("\(latest.formattedValue(for: key)) \(key.displayName(for: post.platform).lowercased())").monospacedDigit()
                } else {
                  Text("No data yet")
                }
              }
            } label: {
              Label(post.platform.displayName, systemImage: post.platform.symbolName)
              if !post.accountHandle.isEmpty { Text(post.accountHandle).lineLimit(1) }
            }
            .font(.callout)
          }
          if posts.count > 5 { Text("And \(posts.count - 5) more posts").font(.caption).foregroundStyle(.secondary) }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A report's finding, its JSON-rendered visuals and where it came from.
struct InsightReportBody: View {
  let report: InsightReport
  let onImprove: () -> Void

  var body: some View {
    let saved = report.dashboard
    VStack(alignment: .leading, spacing: 14) {
      PostReportContent(content: .init(headline: saved?.answer ?? report.findingHeadline, summary: report.findingDetails,
                                       strengths: saved?.strengths ?? [], problems: saved?.problems ?? [], spec: saved?.spec, suggestions: saved?.suggestions ?? []))
        .id(report.lastWrittenAt)
      Button("Improve Flow with Agent…", systemImage: "wand.and.sparkles") {
        Haptics.tap()
        onImprove()
      }
      .buttonStyle(.borderedProminent)
      .help("Open an editable message with this report in the agent window")
      .accessibilityIdentifier("published.improve")
      Text("\(report.scopeSummary)\nWritten by \(report.modelName) \(report.lastWrittenAt.formatted(.relative(presentation: .named))). \(report.caveatText)")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// The written part and the visuals, for a saved report or one that is still arriving.
private struct PostReportContent: View {
  let content: PostReportWriter.Content

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      if !content.headline.isEmpty || !content.summary.isEmpty {
        VStack(alignment: .leading, spacing: 5) {
          if !content.headline.isEmpty { Text(content.headline).font(.title3.weight(.semibold)) }
          if !content.summary.isEmpty { Text(content.summary).foregroundStyle(.secondary) }
        }
      }
      if !content.strengths.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
          Text("What worked").font(.headline)
          ForEach(content.strengths.enumerated(), id: \.offset) { _, strength in
            row(strength.title, strength.detail, note: strength.evidence, symbol: "checkmark.circle.fill", color: .green)
          }
        }
      }
      if !content.problems.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
          Text("What held it back").font(.headline)
          ForEach(content.problems.enumerated(), id: \.offset) { _, problem in
            row(problem.title, problem.detail, note: problem.evidence, symbol: "exclamationmark.circle.fill", color: .orange)
          }
        }
      }
      if let spec = content.spec { AgentJSONUIView(spec: spec) }
      if !content.suggestions.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
          Text("What to change").font(.headline)
          ForEach(content.suggestions.enumerated(), id: \.offset) { _, suggestion in
            row(suggestion.title, suggestion.detail, note: suggestion.target.label, symbol: suggestion.target.symbolName, color: .accentColor)
          }
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .textSelection(.enabled)
  }

  private func row(_ title: String, _ detail: String, note: String?, symbol: String, color: Color) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: symbol).foregroundStyle(color).frame(width: 20).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).fontWeight(.medium)
        if !detail.isEmpty { Text(detail).foregroundStyle(.secondary) }
        if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
      }
    }
    .accessibilityElement(children: .combine)
  }
}

private extension PostSuggestion.Target {
  var label: String {
    switch self {
    case .draft: "For the draft"
    case .flow: "For the flow"
    case .next: "For your next post"
    }
  }

  var symbolName: String {
    switch self {
    case .draft: "doc.text"
    case .flow: "arrow.triangle.branch"
    case .next: "lightbulb"
    }
  }
}

extension StudioController {
  /// Prefill only. The author decides whether to send or edit this request.
  func improveFlow(from report: InsightReport, openWindow: OpenWindowAction) {
    let source: String
    if let id = report.postID, let post = publishedPosts.first(where: { $0.id == id }) {
      source = "my \(post.platform.displayName) post “\(post.title)”"
    } else {
      source = "all posts from my draft “\(report.question)”"
    }
    agentPrompt = """
    Read the report for \(source). Improve the flow’s instructions, keep what worked and explain each change. \
    If the flow is unclear, ask me. Don’t edit the draft, run the flow or publish.

    Report ID \(report.id.uuidString)
    """
    #if os(macOS)
    openWindow(id: AppNavigation.agentWindowID)
    #else
    openAssistant()
    #endif
  }

  /// Refreshing writes reports by itself. Without an agent it leaves them out.
  func writeReports(for posts: [PublishedPost]) {
    writeReports(ReportSubject.refreshing(posts), asked: false)
  }

  func writeReports(_ subjects: [ReportSubject], asked: Bool) {
    guard !subjects.isEmpty, let author = reportAuthor else { return }
    postReports.write(subjects, among: { [weak self] in self?.publishedPosts ?? [] },
                      draftTitle: { [weak self] id in self?.drafts.first { $0.id == id }?.displayTitle },
                      flow: { [weak self] in self?.flow(of: $0) },
                      by: author, in: context, asked: asked) { [weak self] outcome in
      switch outcome {
      case .finished(let count):
        self?.showOverlay(count == 1 ? "Report ready" : "\(count) reports ready", symbol: "checkmark.circle")
      case .failed(let message):
        self?.showOverlay("Couldn’t write the report: \(message)", symbol: "exclamationmark.triangle", isError: true)
      }
    }
  }

  /// The draft a post came from, when it is still there.
  func draft(of post: PublishedPost) -> ContentDraft? {
    post.draftID.flatMap { id in drafts.first { $0.id == id } }
  }

  /// The flow that made a post, when it is still there. Posts without a run only know its name.
  func flow(of post: PublishedPost) -> Workflow? {
    if let id = runs.first(where: { $0.id == post.runID })?.workflowID { return activeWorkflows.first { $0.id == id } }
    let named = activeWorkflows.filter { !post.workflowName.isEmpty && $0.name == post.workflowName }
    return named.count == 1 ? named[0] : nil
  }

  /// Brings in what the server measured while the app was closed. New numbers update both reports.
  func syncNumbers(for post: PublishedPost, force: Bool = false) async throws -> PostServer.History? {
    try await PerformanceTrackingService.sync(post, force: force) { writeReports(for: [post]) }
  }
}
