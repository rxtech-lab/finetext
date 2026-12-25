import Charts
import SwiftUI

/// Section 6 Published dashboard with multi-axis filters, native platform KPIs (0 vs — vs Processing),
/// Swift Charts time-series engagement curves preserving missed-observation gaps, and the latest report.
struct PublishedDashboardView: View {
  @Environment(StudioController.self) private var studio
  @State private var platformFilter: PublishingPlatform? = nil
  @State private var flowFilter: String = "All"
  @State private var languageFilter: String = "All"
  @State private var mediaFilter: String = "All"
  @State private var daysFilter: Int = 30
  @State private var selectedMetric: MetricKey = .impressions
  @State private var pendingDeletion: PublishedPost?
  @State private var addingLink = false
  @State private var refreshRequest = RefreshConfirmation()
  @State private var recording: PublishedPost?

  private var availableFlows: [String] {
    ["All"] + Array(Set(studio.analyticsPosts.map(\.workflowName).filter { !$0.isEmpty })).sorted()
  }

  private var availableLanguages: [String] {
    ["All"] + Array(Set(studio.analyticsPosts.map(\.languageCode))).sorted()
  }

  private var filteredPosts: [PublishedPost] {
    let cutoff = Date.now.addingTimeInterval(-Double(daysFilter) * 86400)
    return studio.analyticsPosts.filter { post in
      (platformFilter == nil || post.platform == platformFilter)
        && (flowFilter == "All" || post.workflowName == flowFilter)
        && (languageFilter == "All" || post.languageCode == languageFilter)
        && (mediaFilter == "All" || post.mediaKindRaw.localizedCaseInsensitiveContains(mediaFilter))
        && (daysFilter >= 3650 || post.publishedAt >= cutoff)
    }
  }

  private var selectedPost: PublishedPost? {
    if let id = studio.selectedPublishedPostID {
      return filteredPosts.first { $0.id == id } ?? filteredPosts.first
    }
    return filteredPosts.first
  }

  var body: some View {
    VStack(spacing: 0) {
      filterBar
      Divider()

      HSplitView {
        postsListColumn
          .frame(minWidth: 260, idealWidth: 300, maxWidth: 360, maxHeight: .infinity)
        postDetailColumn
          .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .toolbar {
      ToolbarItem(placement: .primaryAction) { TopUpButton() }
      ToolbarItem(placement: .primaryAction) {
        Button("Add Link", systemImage: "link.badge.plus") { addingLink = true }
          .labelStyle(.titleAndIcon)
          .help("Add a post published in your browser")
      }
    }
    .confirmRefresh(refreshRequest)
    .sheet(isPresented: $addingLink) {
      PublishedLinkSheet(draftID: studio.analyticsDraft?.id) { post in
        studio.reloadAll()
        if let current = studio.analyticsDraft, current.id != post.draftID {
          studio.analyticsDraft = studio.drafts.first { $0.id == post.draftID }
        }
        if !filteredPosts.contains(where: { $0.id == post.id }) {
          platformFilter = nil
          flowFilter = "All"
          languageFilter = "All"
          mediaFilter = "All"
          daysFilter = 3650
        }
        studio.selectedPublishedPostID = post.id
        studio.showOverlay("Added to Published", symbol: "link.badge.plus")
      }
    }
    .sheet(item: $recording) { post in
      RecordAudienceSheet(post: post) {
        studio.showOverlay("Count saved", symbol: "chart.line.uptrend.xyaxis")
      }
    }
    .onChange(of: studio.analyticsDraft?.id) {
      if !availableFlows.contains(flowFilter) { flowFilter = "All" }
      if !availableLanguages.contains(languageFilter) { languageFilter = "All" }
    }
    .onChange(of: selectedPost?.id, initial: true) {
      studio.selectedPublishedPostID = selectedPost?.id
      if let post = selectedPost {
        let keys = post.manualAudienceMetric.map { [$0] } ?? MetricKey.nativeKeys(for: post.platform)
        if !keys.contains(selectedMetric), let first = keys.first {
          selectedMetric = first
        }
      }
    }
  }

  private var filterBar: some View {
    HStack(spacing: 8) {
      Picker("Platform", selection: $platformFilter) {
        Text("All Platforms").tag(Optional<PublishingPlatform>.none)
        ForEach(PublishingPlatform.socialPlatforms + [.custom]) { p in Text(p.displayName).tag(Optional(p)) }
      }
      .labelsHidden()
      .frame(width: 128)

      Picker("Flow", selection: $flowFilter) {
        ForEach(availableFlows, id: \.self) { f in
          Text(f == "All" ? "All Flows" : f).tag(f)
        }
      }
      .labelsHidden()
      .frame(width: 160)

      Picker("Language", selection: $languageFilter) {
        ForEach(availableLanguages, id: \.self) { l in
          Text(l == "All" ? "All Languages" : l == "und" ? "Unknown" : l.uppercased()).tag(l)
        }
      }
      .labelsHidden()
      .frame(width: 126)

      Picker("Media", selection: $mediaFilter) {
        Text("All Media").tag("All")
        Text("Image").tag("image")
        Text("Video").tag("video")
        Text("Text").tag("text")
      }
      .labelsHidden()
      .frame(width: 108)

      Picker("Date", selection: $daysFilter) {
        Text("Last 7 days").tag(7)
        Text("Last 30 days").tag(30)
        Text("Last 90 days").tag(90)
        Text("All time").tag(3650)
      }
      .labelsHidden()
      .frame(width: 122)

      Spacer()

      Button {
        refreshRequest.ask(studio.analyticsPosts, accounts: studio.accounts) {
          Task { await studio.refreshPublishedAnalytics(manual: true) }
        }
      } label: {
        Label("Refresh", systemImage: "arrow.clockwise")
      }
      .buttonStyle(.bordered)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.bar)
  }

  private var postsListColumn: some View {
    @Bindable var studio = studio
    return List(filteredPosts, selection: $studio.selectedPublishedPostID) { post in
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 6) {
          Image(systemName: post.analyticsState == .reconnectRequired ? "exclamationmark.triangle.fill" : post.platform.symbolName)
            .foregroundStyle(post.analyticsState == .reconnectRequired ? .orange : Color.accentColor)
            .font(.caption)
          Text(post.platform.displayName)
            .font(.caption.weight(.semibold))
          Text(accountLabel(for: post))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
          Spacer()
          Text(post.publishedAt.formatted(date: .abbreviated, time: .omitted))
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }

        Text(post.title)
          .font(.callout.weight(.semibold))
          .lineLimit(1)

        if let key = post.manualAudienceMetric {
          Text(post.latestSnapshot.map { "\($0.formattedValue(for: key)) \(key.displayName.lowercased())" } ?? "Manual tracking")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        } else if post.analyticsState == .reconnectRequired {
          HStack {
            Text("Access expired")
              .font(.caption2)
              .foregroundStyle(.orange)
            Spacer()
            Button("Reconnect") { studio.selectedDestination = .accounts }
              .buttonStyle(.bordered)
              .controlSize(.mini)
          }
        } else if post.analyticsState == .unavailable || post.analyticsState == .revoked {
          Text("Analytics: —")
            .font(.caption2)
            .foregroundStyle(.secondary)
        } else if let latest = post.latestSnapshot,
                  let primaryKey = MetricKey.nativeKeys(for: post.platform).first {
          Text("\(latest.formattedValue(for: primaryKey)) \(primaryKey.displayName.lowercased())\(post.isTrackingPaused ? " · Paused" : "")")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        } else {
          Text(post.isTrackingPaused ? "Tracking paused" : "Collecting snapshots…")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      .padding(.vertical, 4)
      .tag(post.id)
    }
    .listStyle(.inset)
    .contextMenu(forSelectionType: UUID.self) { ids in
      if let post = filteredPosts.first(where: { ids.contains($0.id) }) {
        if post.canPauseTracking {
          trackingButton(for: post)
          Divider()
        }
        Button("Delete…", systemImage: "trash", role: .destructive) {
          pendingDeletion = post
        }
      }
    }
    .onDeleteCommand {
      pendingDeletion = filteredPosts.first { $0.id == studio.selectedPublishedPostID }
    }
    .alert("Delete published record?", isPresented: Binding(
      get: { pendingDeletion != nil },
      set: { if !$0 { pendingDeletion = nil } }
    ), presenting: pendingDeletion) { post in
      Button("Delete", role: .destructive) {
        Task {
          let remaining = filteredPosts.filter { $0.id != post.id }
          guard await studio.deletePublishedPost(post) else { return }
          if !remaining.contains(where: { $0.id == studio.selectedPublishedPostID }) {
            studio.selectedPublishedPostID = remaining.first?.id
          }
          if !availableFlows.contains(flowFilter) { flowFilter = "All" }
          if !availableLanguages.contains(languageFilter) { languageFilter = "All" }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { post in
      Text("This removes “\(post.title)” and its analytics from FineText. The post will stay on \(post.platform.displayName).")
    }
  }

  private func trackingButton(for post: PublishedPost) -> some View {
    let paused = post.isTrackingPaused
    return Button(paused ? "Resume Tracking" : "Pause Tracking", systemImage: paused ? "play" : "pause") {
      Task { await studio.setTrackingPaused(!paused, for: post) }
    }
  }

  private func accountLabel(for post: PublishedPost) -> String {
    studio.accounts.first { $0.id == post.accountID && $0.platform == post.platform }?.accountLabel
      ?? post.accountHandle
  }

  @ViewBuilder
  private var postDetailColumn: some View {
    if let post = selectedPost {
      let nativeKeys = post.manualAudienceMetric.map { [$0] } ?? MetricKey.nativeKeys(for: post.platform)
      let latest = post.latestSnapshot
      let unavailableNames = nativeKeys.filter { latest?.value(for: $0) == nil }.map(\.displayName)

      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          // Header
          HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: 8) {
                Text(post.title)
                  .font(.title2.weight(.semibold))
                Text("· \(post.platform.displayName)")
                  .font(.title3)
                  .foregroundStyle(.secondary)
              }
              Text(accountLabel(for: post)).font(.callout.weight(.medium))
              if post.runID == nil && post.workflowName == "Browser" {
                Text("Published \(post.publishedAt.formatted())")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              } else {
                Text("\(post.workflowName) v\(post.workflowVersionNumber) · \(post.languageCode.uppercased()) · \(post.translationTiming.displayName) · \(post.mediaKindRaw.capitalized)")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
            Spacer()
            if let url = BrowserSharePlan.browserURL(post.publishedURL) {
              Link(destination: url) {
                Label("Open Post", systemImage: "arrow.up.right.square")
              }
              .buttonStyle(.bordered)
            }
          }

          if let metric = post.manualAudienceMetric {
            HStack {
              VStack(alignment: .leading, spacing: 4) {
                Text(metric.displayName).font(.callout).foregroundStyle(.secondary)
                Text(latest?.formattedValue(for: metric) ?? "—").font(.title.bold().monospacedDigit())
              }
              Spacer()
              Button("Record \(metric.displayName)", systemImage: "plus") { recording = post }
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
          } else {
            // KPI Strip
            HStack(spacing: 12) {
              ForEach(nativeKeys) { key in
                VStack(alignment: .leading, spacing: 4) {
                  Text(key.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                  if post.analyticsState == .reconnectRequired {
                    Text("Reconnect")
                      .font(.headline)
                      .foregroundStyle(.orange)
                  } else if post.analyticsState == .unavailable || post.analyticsState == .revoked {
                    Text("—")
                      .font(.title3.weight(.semibold))
                      .foregroundStyle(.secondary)
                  } else {
                    Text(latest?.formattedValue(for: key) ?? "—")
                      .font(.title3.weight(.semibold).monospacedDigit())
                  }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.5)))
              }
            }

            HStack {
              Text("\(latest?.periodKind.displayName ?? "Cumulative totals")\(unavailableNames.isEmpty ? "" : " · \(unavailableNames.joined(separator: ", ")) unavailable")")
                .font(.caption)
                .foregroundStyle(.secondary)
              Spacer()
              if post.remoteStatus == .deletedRemotely {
                Label("Deleted remotely", systemImage: "trash.slash")
                  .font(.caption)
                  .foregroundStyle(.orange)
              }
            }
          }

          // Time-series chart preserving observation gaps!
          VStack(alignment: .leading, spacing: 12) {
            HStack {
              Text("\(selectedMetric.displayName) over time")
                .font(.headline)
              Spacer()
              if nativeKeys.count > 1 {
                Picker("Metric", selection: $selectedMetric) {
                  ForEach(nativeKeys) { k in Text(k.displayName).tag(k) }
                }
                .labelsHidden()
                .frame(width: 150)
              }
            }

            let segments = chartSegments(for: post, metric: selectedMetric)
            if segments.flatMap(\.points).isEmpty {
              VStack(spacing: 6) {
                Image(systemName: "chart.xyaxis.line")
                  .font(.title2)
                  .foregroundStyle(.tertiary)
                Text(post.analyticsState == .reconnectRequired ? "Reconnect \(post.platform.displayName) to resume collecting measurements." : "No measurements recorded for \(selectedMetric.displayName) yet.")
                  .font(.callout)
                  .foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity)
              .frame(height: 190)
              .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            } else {
              Chart {
                ForEach(segments) { segment in
                  ForEach(segment.points) { point in
                    LineMark(
                      x: .value("Hours", point.hoursSincePublish),
                      y: .value(selectedMetric.displayName, point.value),
                      series: .value("Segment", segment.id)
                    )
                    .foregroundStyle(Color.accentColor)
                    .interpolationMethod(.monotone)

                    PointMark(
                      x: .value("Hours", point.hoursSincePublish),
                      y: .value(selectedMetric.displayName, point.value)
                    )
                    .foregroundStyle(Color.accentColor)
                  }
                }
                // Explicitly annotate missed observation gaps so charts never fabricate interpolated lines across missing periods!
                ForEach(post.sortedSnapshots.filter(\.isGap)) { gap in
                  RuleMark(x: .value("Missed", gap.hoursSincePublish))
                    .foregroundStyle(Color.orange.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .annotation(position: .top) {
                      Text("No data")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    }
                }
              }
              .chartXAxisLabel("Hours since publication")
              .frame(height: 210)
              .padding(14)
              .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            }

            if post.manualAudienceMetric != nil {
              Text(latest.map { "Last recorded \($0.capturedAt.formatted())" } ?? "Open the post and record the current total to start the chart.")
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
              if let account = studio.accounts.first(where: { $0.id == post.accountID }) {
                ServerTrackingButton(post: post, account: account)
              }
              HStack {
                if let lastOK = post.lastRefreshSucceededAt {
                  Text("Last refreshed \(lastOK.formatted(.relative(presentation: .named)))")
                } else {
                  Text("Not yet refreshed")
                }
                if post.isTrackingPaused {
                  Text("· \(post.trackingPauseReason)")
                } else if let next = post.nextRefreshAt {
                  Text("· Next refresh \(next.formatted(.relative(presentation: .named)))")
                }
                Spacer()
                if post.canPauseTracking {
                  trackingButton(for: post)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("Refresh This Post") {
                  let acct = studio.accounts.first { $0.id == post.accountID && $0.platform == post.platform }
                  refreshRequest.ask([post], accounts: studio.accounts) {
                    Task {
                      let snapshot = await studio.performanceService.refresh(post: post, account: acct, manual: true)
                      studio.reloadAll()
                      guard post.modelContext != nil else { return }
                      guard let snapshot, !snapshot.isGap else {
                        studio.showOverlay(studio.performanceService.lastError ?? "Couldn’t refresh this post. Check its original account and analytics access.", symbol: "exclamationmark.triangle", isError: true)
                        return
                      }
                      studio.showOverlay("Captured new local snapshot for \(post.title)", symbol: "chart.line.uptrend.xyaxis")
                    }
                  }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(post.isTrackingPaused)
              }
              .font(.caption)
              .foregroundStyle(.secondary)
            }
          }

          VStack(alignment: .leading, spacing: 10) {
            Text("INSIGHTS")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
            Text(studio.analyticsReports.first?.findingHeadline ?? "Explore how your posts performed.")
              .font(.callout.weight(.medium))
            Text("Reports compare posts 24 hours after publishing and can suggest a change to your flow.")
              .font(.caption)
              .foregroundStyle(.secondary)
            HStack(spacing: 10) {
              Button("Open Insights") { studio.selectedDestination = .insights }
                .buttonStyle(.bordered)
              Button("View Reports") {
                studio.showsInsightReports = true
                studio.selectedDestination = .insights
              }
              .buttonStyle(.borderedProminent)
            }
          }
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
          .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
        }
        .padding(24)
      }
    } else {
      ContentUnavailableView("No Published Posts Match Filters", systemImage: "chart.line.uptrend.xyaxis")
    }
  }

  struct ChartSegment: Identifiable {
    let id: Int
    let points: [ChartPoint]
  }

  struct ChartPoint: Identifiable {
    let id: UUID
    let hoursSincePublish: Double
    let value: Int
  }

  /// Splits contiguous valid snapshots into separate chart series around `isGap == true` so Swift Charts
  /// renders an honest visual break instead of connecting across missed observations.
  private func chartSegments(for post: PublishedPost, metric: MetricKey) -> [ChartSegment] {
    var segments: [ChartSegment] = []
    var current: [ChartPoint] = []
    var segIndex = 0
    for snap in post.sortedSnapshots {
      if snap.isGap || snap.isProcessing {
        if !current.isEmpty {
          segments.append(ChartSegment(id: segIndex, points: current))
          segIndex += 1
          current = []
        }
      } else if let val = snap.value(for: metric) {
        current.append(ChartPoint(id: snap.id, hoursSincePublish: snap.hoursSincePublish, value: val))
      }
    }
    if !current.isEmpty {
      segments.append(ChartSegment(id: segIndex, points: current))
    }
    return segments
  }
}
