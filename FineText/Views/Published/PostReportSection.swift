import SwiftData
import SwiftUI

/// The report about one post, written by the default report agent.
struct PostReportSection: View {
  @Environment(StudioController.self) private var studio
  @Query(sort: \InsightReport.createdAt, order: .reverse) private var reports: [InsightReport]
  @Environment(\.openWindow) private var openWindow
  let post: PublishedPost
  /// Opens the settings that choose the agent.
  let onSettings: () -> Void
  @State private var showsAll = false

  var body: some View {
    let report = reports.first { $0.postID == post.id }
    let phase = studio.postReports.phase(post.id)
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Report").font(.headline)
        Spacer()
        if reports.contains(where: { $0.id != report?.id }) {
          Button("All Reports") { showsAll = true }.buttonStyle(.borderless)
        }
        if report != nil && phase == nil { writeButton("Write Again").buttonStyle(.bordered) }
      }
      if let phase {
        HStack(spacing: 10) {
          ProgressView().controlSize(.small)
          Text(phase == .waiting ? "Waiting to write a new report…" : "Writing a new report…").foregroundStyle(.secondary)
          Spacer()
          Button("Cancel") { studio.postReports.cancel(post.id) }.buttonStyle(.bordered)
        }
        .accessibilityIdentifier("published.reportProgress")
      }
      if case .writing(let draft?) = phase {
        PostReportContent(content: draft)
          .animation(.smooth(duration: 0.25), value: draft.spec?.elements.count)
      } else if let report {
        InsightReportBody(report: report).opacity(phase == nil ? 1 : 0.5)
        if phase == nil, report.dashboard?.suggestions?.isEmpty == false {
          Button("Improve with Agent…", systemImage: "wand.and.sparkles", action: improve)
            .labelStyle(.titleOnly)
            .buttonStyle(.borderedProminent)
            .help("Your agent uses this report to improve the draft and flow")
            .accessibilityIdentifier("published.improve")
        }
      } else if phase == nil {
        Text(post.latestSnapshot == nil ? "A report needs numbers. Refresh this post first."
             : "Find out what held this post back and what to change. You get a new report with every refresh.")
          .foregroundStyle(.secondary)
        writeButton("Write Report").labelStyle(.titleOnly).buttonStyle(.borderedProminent)
      }
    }
    #if os(macOS)
    .padding(16)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
    #endif
    .frame(maxWidth: .infinity, alignment: .leading)
    .sheet(isPresented: $showsAll) { InsightReportsSheet(reports: reports) }
    .sensoryFeedback(.selection, trigger: showsAll)
  }

  /// Hands the agent a request the user can change before sending.
  private func improve() {
    Haptics.tap()
    let hasDraft = studio.draft(of: post) != nil, hasFlow = studio.flow(of: post) != nil
    let work = hasDraft ? (hasFlow ? "improve its draft and flow" : "improve its draft")
      : (hasFlow ? "write a better version as a new draft and improve its flow" : "write a better version as a new draft")
    studio.agentPrompt = "Read the report for my \(post.platform.displayName) post “\(post.title)” (\(post.id.uuidString)). Use its suggestions to \(work), so the next post is more compelling."
    #if os(macOS)
    openWindow(id: AppNavigation.agentWindowID)
    #else
    studio.openAssistant()
    #endif
  }

  @ViewBuilder private func writeButton(_ title: String) -> some View {
    if let author = studio.reportAuthor {
      Button(title, systemImage: "sparkles") {
        Haptics.tap()
        studio.writeReports(for: [post], asked: true)
      }
      .disabled(post.latestSnapshot == nil)
      .help("Written by \(author.name)")
      .accessibilityIdentifier("published.writeReport")
    } else {
      Button("Choose a Report Agent…", systemImage: "gearshape", action: onSettings)
        .accessibilityIdentifier("published.chooseReportAgent")
    }
  }
}

/// A report's finding, its JSON-rendered visuals and where it came from.
struct InsightReportBody: View {
  let report: InsightReport

  var body: some View {
    let saved = report.dashboard
    VStack(alignment: .leading, spacing: 14) {
      PostReportContent(content: .init(headline: saved?.answer ?? report.findingHeadline, summary: report.findingDetails,
                                       problems: saved?.problems ?? [], spec: saved?.spec, suggestions: saved?.suggestions ?? []))
        .id(report.id)
      Text("\(report.scopeSummary)\nWritten by \(report.modelName) \(report.createdAt.formatted(.relative(presentation: .named))). \(report.caveatText)")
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
      VStack(alignment: .leading, spacing: 5) {
        Text(content.headline).font(.title3.weight(.semibold))
        if !content.summary.isEmpty { Text(content.summary).foregroundStyle(.secondary) }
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
  /// Refreshing writes reports by itself. Without an agent it leaves them out.
  func writeReports(for posts: [PublishedPost], asked: Bool = false) {
    guard !posts.isEmpty, let author = reportAuthor else { return }
    postReports.write(posts, among: { [weak self] in self?.publishedPosts ?? [] }, flow: { [weak self] in self?.flow(of: $0) },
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

  /// Brings in what the server measured while the app was closed. New numbers get a new report.
  func syncNumbers(for post: PublishedPost, force: Bool = false) async throws -> PostServer.History? {
    let before = post.snapshots.count
    let history = try await PerformanceTrackingService.sync(post, force: force)
    if post.modelContext != nil, post.snapshots.count > before { writeReports(for: [post]) }
    return history
  }
}
