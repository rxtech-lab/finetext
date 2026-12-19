import SwiftUI

/// Section 7 Agent-powered Insights destination: local-first analysis, explicit Cloud Data-Sharing Notice sheet,
/// transparent exclusions & sample caveats, supporting/excluded post inspection, and reviewable flow revision diffs.
struct InsightsView: View {
  @Environment(StudioController.self) private var studio
  @State private var question = "Do shorter openings get more replies on X?"
  @State private var modelMode: InsightModelMode = .local
  @State private var platformFilter: PublishingPlatform? = .x
  @State private var daysWindow: Int = 30
  @State private var activeReport: InsightReport?
  @State private var pendingCloudManifest: CloudDataSharingManifest?
  @State private var showSupportingPostsSheet = false
  @State private var showExcludedPostsSheet = false

  private let suggestedPrompts = [
    "Do shorter openings get more replies on X?",
    "Do Japanese translations perform better when translated before rewriting?",
    "Which of my flows produces the most engagement?",
    "Do videos outperform images on my accounts?",
  ]

  var body: some View {
    VStack(spacing: 0) {
      headerBar
      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          queryPanel

          if let report = activeReport ?? studio.insightReports.first {
            findingCard(report)
            if report.hasSuggestedRevision {
              suggestedRevisionCard(report)
            }
          } else {
            ContentUnavailableView(
              "Ask About Your Published History",
              systemImage: "sparkles.rectangle.stack",
              description: Text("FineText compares posts at similar ages, separates accounts, discloses exclusions, and proposes reviewable flow revisions.")
            )
            .padding(.top, 40)
          }
        }
        .padding(24)
      }
    }
    .onAppear {
      if activeReport == nil && studio.insightReports.isEmpty && !studio.publishedPosts.isEmpty {
        Task {
          activeReport = await studio.runInsightQuery(
            question: question,
            platformFilter: platformFilter,
            daysWindow: daysWindow,
            modelMode: .local
          )
        }
      } else if activeReport == nil {
        activeReport = studio.insightReports.first
      }
    }
    .sheet(item: $pendingCloudManifest) { manifest in
      CloudDataSharingSheet(
        manifest: manifest,
        onUseLocal: {
          modelMode = .local
          Task {
            activeReport = await studio.runInsightQuery(
              question: manifest.question,
              platformFilter: platformFilter,
              daysWindow: daysWindow,
              modelMode: .local
            )
          }
        },
        onContinueCloud: {
          Task {
            activeReport = await studio.runInsightQuery(
              question: manifest.question,
              platformFilter: platformFilter,
              daysWindow: daysWindow,
              modelMode: .cloud
            )
          }
        }
      )
    }
    .sheet(isPresented: $showSupportingPostsSheet) {
      if let report = activeReport ?? studio.insightReports.first {
        EvidencePostsSheet(
          title: "Supporting Comparable Posts (\(report.supportingPostIDs.count))",
          posts: studio.publishedPosts.filter { report.supportingPostIDs.contains($0.id) }
        )
      }
    }
    .sheet(isPresented: $showExcludedPostsSheet) {
      if let report = activeReport ?? studio.insightReports.first {
        EvidencePostsSheet(
          title: "Excluded Posts (\(report.excludedPostIDs.count))",
          posts: studio.publishedPosts.filter { report.excludedPostIDs.contains($0.id) },
          reasons: report.exclusionReasons
        )
      }
    }
  }

  private var headerBar: some View {
    HStack(spacing: 12) {
      Text("Insights")
        .font(.headline)
      Spacer()
      Text("Model")
        .font(.caption)
        .foregroundStyle(.secondary)
      Picker("Model", selection: $modelMode) {
        ForEach(InsightModelMode.allCases) { m in Text(m.displayName).tag(m) }
      }
      .labelsHidden()
      .frame(width: 145)

      Button("New Query") {
        question = ""
      }
      .buttonStyle(.bordered)
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 10)
    .background(.bar)
  }

  private var queryPanel: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        Text("Ask")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.secondary)
        TextField("Ask a question about your published posts…", text: $question)
          .textFieldStyle(.roundedBorder)
          .onSubmit { triggerAnalysis() }
        Button("Ask") { triggerAnalysis() }
          .buttonStyle(.borderedProminent)
          .disabled(question.trimmed.isEmpty)
      }

      HStack(spacing: 12) {
        Text("Scope")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        Picker("Platform", selection: $platformFilter) {
          Text("All Platforms").tag(Optional<PublishingPlatform>.none)
          ForEach(PublishingPlatform.allCases) { p in Text(p.displayName).tag(Optional(p)) }
        }
        .labelsHidden()
        .frame(width: 130)

        Picker("Window", selection: $daysWindow) {
          Text("Last 7 days").tag(7)
          Text("Last 30 days").tag(30)
          Text("Last 90 days").tag(90)
        }
        .labelsHidden()
        .frame(width: 125)

        Text("· 24h after publishing")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(suggestedPrompts, id: \.self) { prompt in
            Button(prompt) {
              question = prompt
              triggerAnalysis()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }
        }
      }
    }
    .padding(16)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
  }

  private func findingCard(_ report: InsightReport) -> some View {
    let maxMedian = max(report.comparisons.map(\.medianValue).max() ?? 1, 0.1)

    return VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("FINDING")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        Spacer()
        Text("\(report.scopeSummary) · \(report.modelMode.displayName)")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Text(report.findingHeadline)
        .font(.title3.weight(.semibold))
      Text(report.findingDetails)
        .font(.callout)
        .foregroundStyle(.secondary)

      // Horizontal comparison table (matching Section 7 mockup)
      VStack(spacing: 10) {
        HStack {
          Text("Group").frame(width: 210, alignment: .leading)
          Text("Posts").frame(width: 54, alignment: .trailing)
          Text(report.comparisons.first?.metricLabel ?? "Metric").padding(.leading, 12)
          Spacer()
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)

        ForEach(report.comparisons) { group in
          HStack(spacing: 12) {
            Text(group.groupName)
              .font(.callout)
              .frame(width: 210, alignment: .leading)
            Text("\(group.postCount)")
              .font(.callout.monospacedDigit())
              .frame(width: 54, alignment: .trailing)
            GeometryReader { geo in
              let width = max(8, geo.size.width * CGFloat(group.medianValue / maxMedian))
              RoundedRectangle(cornerRadius: 4)
                .fill(Color.accentColor.opacity(0.85))
                .frame(width: width, height: 14)
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 20)
            Text(group.formattedValue)
              .font(.callout.weight(.semibold).monospacedDigit())
              .frame(width: 52, alignment: .trailing)
          }
        }
      }
      .padding(14)
      .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))

      VStack(alignment: .leading, spacing: 4) {
        Text("\(report.comparablePostCount) comparable posts · \(report.excludedPostCount) excluded")
          .font(.callout.weight(.medium))
        if !report.exclusionReasons.isEmpty {
          Text(report.exclusionReasons.map { "\($0.count) \($0.reason)" }.joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Text(report.caveatText)
          .font(.caption)
          .foregroundStyle(.orange)
          .padding(.top, 4)
      }

      HStack(spacing: 10) {
        Button("View Supporting Posts") { showSupportingPostsSheet = true }
          .buttonStyle(.bordered)
        Button("See Excluded Posts") { showExcludedPostsSheet = true }
          .buttonStyle(.bordered)
          .disabled(report.excludedPostCount == 0)
      }
    }
    .padding(18)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
  }

  private func suggestedRevisionCard(_ report: InsightReport) -> some View {
    let targetWorkflow = studio.workflows.first { $0.id == report.suggestedWorkflowID }
    let nextVersion = (targetWorkflow?.currentVersionNumber ?? (report.suggestedBaseVersion ?? 1)) + 1

    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("SUGGESTED FLOW REVISION")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        Spacer()
        if let applied = report.appliedVersionNumber {
          Label("Saved as v\(applied)", systemImage: "checkmark.circle.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.green)
        }
      }

      Text("\(report.suggestedWorkflowName ?? "Workflow") v\(report.suggestedBaseVersion ?? 1) → v\(nextVersion) draft")
        .font(.headline)

      if let stepTitle = report.suggestedStepTitle {
        Text("Step: \(stepTitle)")
          .font(.callout)
          .foregroundStyle(.secondary)
      }

      VStack(alignment: .leading, spacing: 6) {
        if let old = report.oldInstruction {
          HStack(alignment: .top, spacing: 8) {
            Text("-").font(.system(.callout, design: .monospaced)).foregroundStyle(.red)
            Text(old).font(.callout).foregroundStyle(.secondary)
          }
          .padding(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        if let updated = report.newInstruction {
          HStack(alignment: .top, spacing: 8) {
            Text("+").font(.system(.callout, design: .monospaced)).foregroundStyle(.green)
            Text(updated).font(.callout.weight(.medium))
          }
          .padding(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        }
      }

      HStack {
        Text("Existing flow versions remain unchanged until you save this revision.")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Save as Flow v\(nextVersion)") {
          guard let wf = targetWorkflow else { return }
          if let created = studio.insightsService.applySuggestedRevision(report: report, to: wf) {
            studio.reloadAll()
            studio.showOverlay("Created \(wf.name) v\(created.versionNumber) (v\(created.versionNumber - 1) preserved)", symbol: "checkmark.circle")
          }
        }
        .buttonStyle(.borderedProminent)
        .disabled(targetWorkflow == nil || report.appliedVersionNumber != nil)
      }
    }
    .padding(18)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.35)))
  }

  private func triggerAnalysis() {
    guard !question.trimmed.isEmpty else { return }
    if modelMode == .cloud {
      pendingCloudManifest = studio.insightsService.buildCloudSharingManifest(
        question: question,
        posts: studio.publishedPosts,
        platformFilter: platformFilter,
        daysWindow: daysWindow,
        modelName: "Cloud Model"
      )
    } else {
      Task {
        activeReport = await studio.runInsightQuery(
          question: question,
          platformFilter: platformFilter,
          daysWindow: daysWindow,
          modelMode: .local
        )
      }
    }
  }
}

/// Full-height macOS Cloud Data-Sharing Notice sheet shown before any cloud model sees local history.
struct CloudDataSharingSheet: View {
  @Environment(\.dismiss) private var dismiss
  let manifest: CloudDataSharingManifest
  let onUseLocal: () -> Void
  let onContinueCloud: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label("Analyze with a cloud model?", systemImage: "icloud.and.arrow.up")
          .font(.headline)
        Spacer()
      }
      .padding(18)

      Divider()

      VStack(alignment: .leading, spacing: 14) {
        Text("This request will include:")
          .font(.callout.weight(.semibold))

        VStack(alignment: .leading, spacing: 8) {
          Label("\(manifest.selectedPostCount) selected post captions", systemImage: "text.quote")
          Label("Engagement measurements (impressions, likes, replies)", systemImage: "chart.bar")
          Label("Publication times and flow settings", systemImage: "clock")
        }
        .font(.callout)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))

        Label(manifest.excludedSummary, systemImage: "lock.shield")
          .font(.caption)
          .foregroundStyle(.secondary)

        Spacer()
      }
      .padding(18)

      Divider()

      HStack {
        Button("Use Local Model") {
          dismiss()
          onUseLocal()
        }
        .buttonStyle(.bordered)

        Spacer()

        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)

        Button("Continue") {
          dismiss()
          onContinueCloud()
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(minWidth: 480, minHeight: 350)
  }
}

struct EvidencePostsSheet: View {
  @Environment(\.dismiss) private var dismiss
  let title: String
  let posts: [PublishedPost]
  var reasons: [InsightExclusionReason] = []

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(title).font(.headline)
        Spacer()
        Button("Done") { dismiss() }
      }
      .padding(18)
      Divider()

      if !reasons.isEmpty {
        HStack {
          Text(reasons.map { "\($0.count) \($0.reason)" }.joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(.background.secondary)
        Divider()
      }

      List(posts) { post in
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(post.title).font(.callout.weight(.semibold))
            Spacer()
            Text("\(post.openingSentenceWordCount) opening words · \(post.analyticsState.displayName)")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
          Text(post.caption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(.vertical, 3)
      }
    }
    .frame(minWidth: 520, minHeight: 420)
  }
}
