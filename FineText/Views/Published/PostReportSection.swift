import SwiftData
import SwiftUI

/// The report about one post, written by the default report agent.
struct PostReportSection: View {
  @Environment(StudioController.self) private var studio
  @Query(sort: \InsightReport.createdAt, order: .reverse) private var reports: [InsightReport]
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
        PostReportContent(headline: draft.headline, summary: draft.summary, spec: draft.spec)
          .animation(.smooth(duration: 0.25), value: draft.spec?.elements.count)
      } else if let report {
        InsightReportBody(report: report).opacity(phase == nil ? 1 : 0.5)
      } else if phase == nil {
        Text(post.latestSnapshot == nil ? "A report needs numbers. Refresh this post first."
             : "Find out how this post did and what to try next. You get a new report with every refresh.")
          .foregroundStyle(.secondary)
        writeButton("Write Report").buttonStyle(.borderedProminent)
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
      PostReportContent(headline: saved?.answer ?? report.findingHeadline, summary: report.findingDetails, spec: saved?.spec)
        .id(report.id)
      Text("\(report.scopeSummary)\nWritten by \(report.modelName) \(report.createdAt.formatted(.relative(presentation: .named))). \(report.caveatText)")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// The written part and the visuals, for a saved report or one that is still arriving.
private struct PostReportContent: View {
  let headline: String
  let summary: String
  let spec: AgentUISpec?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 5) {
        Text(headline).font(.title3.weight(.semibold))
        if !summary.isEmpty { Text(summary).foregroundStyle(.secondary) }
      }
      .fixedSize(horizontal: false, vertical: true)
      .textSelection(.enabled)
      if let spec { AgentJSONUIView(spec: spec) }
    }
  }
}

extension StudioController {
  /// Refreshing writes reports by itself. Without an agent it leaves them out.
  func writeReports(for posts: [PublishedPost], asked: Bool = false) {
    guard !posts.isEmpty, let author = reportAuthor else { return }
    postReports.write(posts, among: { [weak self] in self?.publishedPosts ?? [] }, by: author, in: context, asked: asked) { [weak self] outcome in
      switch outcome {
      case .finished(let count):
        self?.showOverlay(count == 1 ? "Report ready" : "\(count) reports ready", symbol: "checkmark.circle")
      case .failed(let message):
        self?.showOverlay("Couldn’t write the report: \(message)", symbol: "exclamationmark.triangle", isError: true)
      }
    }
  }

  /// Brings in what the server measured while the app was closed. New numbers get a new report.
  func syncNumbers(for post: PublishedPost, force: Bool = false) async throws -> PostServer.History? {
    let before = post.snapshots.count
    let history = try await PerformanceTrackingService.sync(post, force: force)
    if post.modelContext != nil, post.snapshots.count > before { writeReports(for: [post]) }
    return history
  }
}
