import Charts
import SwiftUI

/// Section 6 Published dashboard with multi-axis filters, native platform KPIs (0 vs — vs Processing),
/// one tracking card, Swift Charts time-series engagement curves preserving missed-observation gaps, and the post's report.
struct PublishedDashboardView: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.openSettings) private var openSettings
  @AppStorage(DefaultsKey.settingsTab) private var settingsTab = SettingsTab.general
  @State private var platformFilter: PublishingPlatform? = nil
  @State private var flowFilter: String = "All"
  @State private var languageFilter: String = "All"
  @State private var mediaFilter: String = "All"
  @State private var daysFilter: Int = 30
  @State private var selectedMetric: MetricKey = .impressions
  @State private var pendingDeletion: PublishedPost?
  @State private var editingPost: PublishedPost?
  @State private var startingPost: PublishedPost?
  @State private var addingLink = false
  @State private var refreshRequest = RefreshConfirmation()
  @State private var recording: AudienceAction?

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
      if let draftID = studio.analyticsDraft?.id ?? selectedPost?.draftID {
        ToolbarItem(placement: .primaryAction) {
          DraftReportButton(draftID: draftID) {
            settingsTab = .general
            openSettings()
          }
          .labelStyle(.titleAndIcon)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
      }
      ToolbarItem(placement: .primaryAction) { TopUpButton() }
      ToolbarItem(placement: .primaryAction) {
        Button("Add Link", systemImage: "link.badge.plus") { addingLink = true }
          .labelStyle(.titleAndIcon)
          .help("Add a post published in your browser")
      }
      ToolbarSpacer(.fixed, placement: .primaryAction)
      AgentAndDraftToolbar()
    }
    .confirmRefresh(refreshRequest, writesReports: studio.reportAuthor != nil)
    .startTracking($startingPost, account: startingPost.flatMap(account(for:)))
    .sheet(item: $editingPost) { post in
      EditPublishedPostSheet(post: post) {
        studio.reloadAll()
        studio.selectedPublishedPostID = post.id
        studio.showOverlay("Analytics account updated", symbol: "checkmark.circle")
      }
    }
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
    .sheet(item: $recording) { action in
      RecordAudienceSheet(action: action) {
        studio.selectedPublishedPostID = action.post.id
        if let metric = action.post.audienceMetric { selectedMetric = metric }
        studio.showOverlay(action.editing ? "Count updated" : "Count saved", symbol: "chart.line.uptrend.xyaxis")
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

        if post.platform == .medium {
          let resolved = post.resolvedMediumStats()
          if let views = resolved.value(for: .views) {
            Text("\(views.formatted()) views")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          } else if let claps = resolved.value(for: .claps) {
            Text("\(claps.formatted()) claps")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          }
          if let status = post.trackingStatus(account: account(for: post)) { PostTrackingLabel(status: status) }
        } else if let key = post.manualAudienceMetric {
          Text(post.latestSnapshot.map { "\($0.formattedValue(for: key)) \(key.displayName.lowercased())" } ?? "Manual tracking")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        } else {
          if let latest = post.latestSnapshot, let primaryKey = post.audienceMetric,
             latest.manualEntryID != nil || post.trackingStatus(account: account(for: post)) != .unavailable {
            Text("\(latest.formattedValue(for: primaryKey)) \(primaryKey.displayName.lowercased())")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          }
          if let status = post.trackingStatus(account: account(for: post)) { PostTrackingLabel(status: status) }
        }
      }
      .padding(.vertical, 4)
      .tag(post.id)
    }
    .listStyle(.inset)
    .contextMenu(forSelectionType: UUID.self) { ids in
      if let post = filteredPosts.first(where: { ids.contains($0.id) }) {
        AudienceMenu(post: post, action: $recording)
        if post.canEditTrackingAccount {
          Button("Edit…", systemImage: "pencil") { editingPost = post }
        }
        switch post.trackingStatus(account: account(for: post)) {
        case .on:
          Button("Stop Tracking", systemImage: "moon.zzz") { Task { await studio.stopTracking(post) } }
          Divider()
        case .off:
          Button("Start Tracking", systemImage: "play") { startingPost = post }
          Divider()
        default: EmptyView()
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

  private func account(for post: PublishedPost) -> PublishingAccount? {
    studio.accounts.first { $0.id == post.accountID && $0.platform == post.platform }
  }

  private func accountLabel(for post: PublishedPost) -> String {
    account(for: post)?.accountLabel ?? post.accountHandle
  }

  @ViewBuilder
  private var postDetailColumn: some View {
    if let post = selectedPost {
      let nativeKeys = post.manualAudienceMetric.map { [$0] } ?? MetricKey.nativeKeys(for: post.platform)
      let latest = post.latestSnapshot
      let platformSnapshot = latest?.manualEntryID == nil ? latest : post.sortedSnapshots.last { !$0.isGap && $0.manualEntryID == nil }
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
                if post.platform == .medium, let status = post.mediumPublishStatus, status != "public" {
                  Text(status == "draft" ? "Draft on Medium" : "Unlisted")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                }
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
            if post.platform == .flowcyBlog { BlogUpdate(post: post) }
            if let url = BrowserSharePlan.browserURL(post.publishedURL) {
              Link(destination: url) {
                Label("Open Post", systemImage: "arrow.up.right.square")
              }
              .buttonStyle(.bordered)
            }
          }

          PostTrackingCard(post: post, account: account(for: post), onChooseAccount: { editingPost = post },
                           onReconnect: { studio.selectedDestination = .accounts })

          if post.platform == .medium {
            let resolved = post.resolvedMediumStats()
            VStack(alignment: .leading, spacing: 12) {
              HStack(spacing: 12) {
                ForEach(MediumStatsResolver.supportedKeys) { key in
                  let m = resolved.measurement(for: key)
                  VStack(alignment: .leading, spacing: 4) {
                    Text(key.displayName(for: .medium))
                      .font(.caption)
                      .foregroundStyle(.secondary)
                    Text(m.map { $0.value.formatted() } ?? "—")
                      .font(.title3.weight(.semibold).monospacedDigit())
                      .foregroundStyle(m == nil ? .secondary : .primary)
                    if let m {
                      Text("\(m.source.displayName) · \(m.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    } else {
                      Text("Not recorded")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    }
                  }
                  .padding(12)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                  .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.5)))
                }
              }

              HStack(spacing: 10) {
                if let ratio = resolved.readRatio {
                  Label("Read Ratio: \(ratio.formatted(.percent.precision(.fractionLength(0))))", systemImage: "book.pages")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                } else {
                  Text("Read Ratio: —")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Link(destination: MediumPublishingConnector.statsURL) {
                  Label("Open Medium Stats", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.bordered)
                if !post.manualCounts.isEmpty {
                  Button("Edit…", systemImage: "pencil.line") { recording = AudienceAction(post: post, editing: true) }
                    .buttonStyle(.bordered)
                }
                Button("Log Stats (Free)", systemImage: "plus") { recording = AudienceAction(post: post) }
                  .buttonStyle(.borderedProminent)
              }
            }
          } else if let metric = post.manualAudienceMetric {
            HStack {
              VStack(alignment: .leading, spacing: 4) {
                Text(metric.displayName(for: post.platform)).font(.callout).foregroundStyle(.secondary)
                Text(latest?.formattedValue(for: metric) ?? "—").font(.title.bold().monospacedDigit())
              }
              Spacer()
              if !post.manualCounts.isEmpty {
                Button("Edit…", systemImage: "pencil.line") { recording = AudienceAction(post: post, editing: true) }
              }
              Button("Record \(metric.displayName)", systemImage: "plus") { recording = AudienceAction(post: post) }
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
                  if let measurement = key == post.audienceMetric ? latest : platformSnapshot {
                    Text(measurement.formattedValue(for: key))
                      .font(.title3.weight(.semibold).monospacedDigit())
                  } else if post.analyticsState == .reconnectRequired {
                    Text("Reconnect")
                      .font(.headline)
                      .foregroundStyle(.orange)
                  } else {
                    Text("—")
                      .font(.title3.weight(.semibold))
                      .foregroundStyle(.secondary)
                  }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.5)))
              }
            }

            HStack {
              if latest?.manualEntryID != nil, let metric = post.audienceMetric {
                Text("Manual \(metric.displayName.lowercased())" + (platformSnapshot.map { " · Other metrics from \($0.capturedAt.formatted())" } ?? ""))
                  .font(.caption).foregroundStyle(.secondary)
                Button("Edit…") { recording = AudienceAction(post: post, editing: true) }.buttonStyle(.link)
              } else {
                Text("\(latest?.periodKind.displayName ?? "Cumulative totals")\(unavailableNames.isEmpty ? "" : " · \(unavailableNames.joined(separator: ", ")) unavailable")")
                  .font(.caption).foregroundStyle(.secondary)
              }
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
              Text("\(selectedMetric.displayName(for: post.platform)) over time")
                .font(.headline)
              Spacer()
              if nativeKeys.count > 1 {
                Picker("Metric", selection: $selectedMetric) {
                  ForEach(nativeKeys) { k in Text(k.displayName(for: post.platform)).tag(k) }
                }
                .labelsHidden()
                .frame(width: 150)
              }
            }

            let points = PublishedMetricChart.points(for: post, metric: selectedMetric)
            if !points.contains(where: { $0.value != nil }) {
              VStack(spacing: 6) {
                Image(systemName: "chart.xyaxis.line")
                  .font(.title2)
                  .foregroundStyle(.tertiary)
                Text(post.analyticsState == .reconnectRequired ? "Reconnect \(post.platform.displayName) to resume collecting measurements." : "No measurements recorded for \(selectedMetric.displayName(for: post.platform)) yet.")
                  .font(.callout)
                  .foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity)
              .frame(height: 190)
              .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            } else {
              PublishedMetricChart(points: points, metric: selectedMetric, platform: post.platform)
                .id(selectedMetric)
                .frame(height: 210)
                .padding(14)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            }

            if post.manualAudienceMetric != nil {
              Text(latest.map { "Last recorded \($0.capturedAt.formatted())" } ?? "Open the post and record the current total to start the chart.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }

          if !post.platform.isEmail {
            PostReportSection(subject: .post(post.id)) {
              settingsTab = .general
              openSettings()
            }
          }
        }
        .padding(24)
      }
    } else {
      ContentUnavailableView("No Published Posts Match Filters", systemImage: "chart.line.uptrend.xyaxis")
    }
  }
}

private struct PublishedMetricChart: View {
  struct Point: Identifiable {
    let id: UUID
    let hours: Double
    let capturedAt: Date
    let value: Int?
    let isGap: Bool
    let segment: Int
  }

  let points: [Point]
  let metric: MetricKey
  let platform: PublishingPlatform
  @State private var hoveredID: UUID?

  static func points(for post: PublishedPost, metric: MetricKey) -> [Point] {
    var segment = 0
    return post.sortedSnapshots.compactMap { snapshot in
      // Break the line at missed or delayed observations, keeping both available for inspection.
      if snapshot.isGap || snapshot.isProcessing { segment += 1 }
      let value = snapshot.value(for: metric)
      guard value != nil || snapshot.isGap || snapshot.isProcessing else { return nil }
      return Point(id: snapshot.id, hours: snapshot.hoursSincePublish, capturedAt: snapshot.capturedAt,
                   value: value, isGap: snapshot.isGap, segment: segment)
    }
  }

  var body: some View {
    Chart(points) { point in
      if let value = point.value {
        LineMark(
          x: .value("Hours", point.hours),
          y: .value(metric.displayName(for: platform), value),
          series: .value("Segment", point.segment)
        )
        .foregroundStyle(Color.accentColor)
        .interpolationMethod(.monotone)

        PointMark(x: .value("Hours", point.hours), y: .value(metric.displayName(for: platform), value))
          .foregroundStyle(Color.accentColor)
          .symbolSize(hoveredID == point.id ? 100 : 50)
      } else {
        RuleMark(x: .value("Hours", point.hours))
          .foregroundStyle(Color.orange.opacity(0.45))
          .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
          .annotation(position: .top) {
            Text(point.isGap ? "No data" : "Processing").font(.caption2).foregroundStyle(.orange)
          }
      }
    }
    .chartXAxisLabel("Hours since publication")
    .chartOverlay { proxy in
      ChartHoverArea<Double>(proxy: proxy) { hours in
        hoveredID = hours.flatMap { hour in
          points.min { abs($0.hours - hour) < abs($1.hours - hour) }?.id
        }
      }
      .overlay {
        GeometryReader { geometry in
          if let frame = proxy.plotFrame, let point = points.first(where: { $0.id == hoveredID }),
             let x = proxy.position(forX: point.hours) {
            let plot = geometry[frame]
            let placeRight = x < plot.width / 2
            Rectangle()
              .fill(.secondary.opacity(0.45))
              .frame(width: 1, height: plot.height)
              .position(x: plot.minX + x, y: plot.midY)
            legend(for: point)
              .frame(width: placeRight ? plot.width - x : x, alignment: placeRight ? .leading : .trailing)
              .offset(x: plot.minX + (placeRight ? x + 10 : -10), y: plot.minY + 6)
          }
        }
        .allowsHitTesting(false)
      }
    }
  }

  private func legend(for point: Point) -> some View {
    let elapsed = Duration.seconds(point.hours * 3600).formatted(
      .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
    let value = point.value?.formatted() ?? (point.isGap ? "No data" : "Processing")
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 5) {
        Circle().fill(point.value == nil ? Color.orange : Color.accentColor).frame(width: 7, height: 7)
        Text(metric.displayName(for: platform))
        Text(value).fontWeight(.semibold)
      }
      Text("\(elapsed) after publication")
      Text(point.capturedAt, format: .dateTime.month().day().hour().minute())
        .foregroundStyle(.secondary)
    }
    .font(.caption.monospacedDigit())
    .fixedSize()
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(.regularMaterial, in: .rect(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
  }
}
