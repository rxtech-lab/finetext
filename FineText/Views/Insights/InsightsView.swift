import SwiftUI
import RxAgentSDK

struct InsightsView: View {
  @Environment(StudioController.self) private var studio
  @State private var question = ""
  @State private var platformFilter: PublishingPlatform? = .x
  @State private var daysWindow = 30
  @State private var activeReport: InsightReport?
  @State private var showSupportingPostsSheet = false
  @State private var showExcludedPostsSheet = false
  @State private var confirmSharing = false
  @State private var task: Task<Void, Never>?
  @State private var sending = ""
  @State private var engine = "local"
  @State private var showClients = false
  private let manager = FineTextAgents.manager

  private var turns: [InsightReport] {
    guard let activeReport else { return [] }
    return studio.analyticsReports.filter {
      ($0.conversationID ?? $0.id) == (activeReport.conversationID ?? activeReport.id)
    }.reversed()
  }

  private var conversations: [InsightReport] {
    var seen = Set<UUID>()
    return studio.analyticsReports.filter { seen.insert($0.conversationID ?? $0.id).inserted }
  }

  private var engines: [(id: String, name: String)] {
    var items = [("local", "Local on Mac"), ("cloud", "Cloud Model"),
                 (AgentClientID.codex.rawValue, "Codex"), (AgentClientID.claudeCode.rawValue, "Claude Code")]
    if manager.antigravity != nil { items.append((AgentClientID.antigravity.rawValue, "Antigravity")) }
    for profile in manager.profiles where profile.enabled {
      items.append((AgentClientID.acp(profile.id).rawValue, profile.installation.name))
    }
    return items
  }

  private var engineName: String { engines.first { $0.id == engine }?.name ?? "Unavailable" }

  var body: some View {
    HSplitView {
      // Only the split view sets the column widths. Changing reports must not
      // feed the intrinsic sizes of either pane back into the divider position.
      GeometryReader { _ in
        VStack(spacing: 0) {
          chatHeader
          Divider()
          transcript
        }
        .environment(\.agentTheme, .compact)
      }
      .frame(minWidth: 296, idealWidth: 460, maxWidth: 520)
      GeometryReader { _ in
        dashboard.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(minWidth: 375, maxWidth: .infinity)
    }
    .onChange(of: studio.analyticsDraft?.id, initial: true) {
      task?.cancel()
      activeReport = studio.analyticsReports.first
      if studio.analyticsDraft == nil, activeReport == nil, !studio.analyticsPosts.isEmpty, task == nil, question.isEmpty, engine == "local" {
        question = "Do shorter openings get more replies on X?"
        send()
      }
    }
    .task { await manager.refresh(checkUpdates: false) }
    .onDisappear { task?.cancel() }
    .sheet(isPresented: $showClients) {
      AgentClientSettingsView(manager: manager).frame(width: 740, height: 560)
    }
    .alert("Share analysis with \(engineName)?", isPresented: $confirmSharing) {
      Button("Continue") { send() }
      Button("Use Local Analysis") { engine = "local"; send() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Even locally installed agents may use online services. This sends your question, up to four previous exchanges, account handle, time range, group names and aggregate metrics. Post captions and credentials are excluded from the prompt.")
    }
    .sheet(isPresented: $showSupportingPostsSheet) {
      if let report = activeReport {
        EvidencePostsSheet(title: "Supporting Posts (\(report.supportingPostIDs.count))",
          posts: studio.analyticsPosts.filter { report.supportingPostIDs.contains($0.id) })
      }
    }
    .sheet(isPresented: $showExcludedPostsSheet) {
      if let report = activeReport {
        EvidencePostsSheet(title: "Excluded Posts (\(report.excludedPostIDs.count))",
          posts: studio.analyticsPosts.filter { report.excludedPostIDs.contains($0.id) }, reasons: report.exclusionReasons)
      }
    }
  }

  private var chatHeader: some View {
    HStack {
      Menu {
        ForEach(conversations) { report in
          Button(report.question) {
            question = ""
            activeReport = report
          }
        }
      } label: {
        Label("Chats", systemImage: "clock.arrow.circlepath")
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .disabled(conversations.isEmpty)
      Spacer()
      Button("New Chat", systemImage: "square.and.pencil") {
        activeReport = nil
        question = ""
      }
      .buttonStyle(.borderless)
    }
    .disabled(task != nil)
    .padding(.horizontal, 16)
    .frame(height: 46)
  }

  private var composerTheme: AgentTheme {
    var theme = AgentTheme.compact
    theme.toolChrome = .clear
    theme.toolBorder = .clear
    theme.composerLines = 2 ... 8
    theme.accent = .accentColor
    theme.onAccent = .white
    return theme
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
        composerMenu(platformFilter?.displayName ?? "All platforms", icon: "globe") {
          Picker("Platform", selection: $platformFilter) {
            Text("All platforms").tag(nil as PublishingPlatform?)
            ForEach(PublishingPlatform.socialPlatforms, id: \.self) { platform in
              Text(platform.displayName).tag(Optional(platform))
            }
          }
        }
        .help("Filter by platform")
        composerMenu("\(daysWindow) days", icon: "calendar") {
          Picker("Period", selection: $daysWindow) {
            ForEach([7, 30, 90, 180, 365], id: \.self) { days in Text("Last \(days) days").tag(days) }
          }
        }
        .help("Last \(daysWindow) days")
      }
      .fixedSize()
      .disabled(task != nil)
      .padding(.horizontal, 12)
      .padding(.top, 12)

      AgentComposer(text: $question, isStreaming: task != nil, placeholder: "Ask about your posts…",
                    history: turns.map(\.question), onSend: submit, onStop: { task?.cancel() }) {
        composerMenu(engineName, icon: engine == "local" ? "desktopcomputer" : "sparkles") {
          Picker("Analyze with", selection: $engine) {
            ForEach(engines, id: \.id) { item in Text(item.name).tag(item.id) }
          }
          Divider()
          Button("Manage Agents…") { showClients = true }
        }
        .disabled(task != nil)
      }
      .environment(\.agentTheme, composerTheme)
      // The SDK includes outer padding for a standalone input.
      .padding(.horizontal, -8)
      .padding(.top, -8)
      .padding(.bottom, -12)
    }
    .background {
      RoundedRectangle(cornerRadius: 20, style: .continuous)
        .fill(.regularMaterial)
        .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
    }
    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.separator.opacity(0.65)))
    .padding(.horizontal, 14)
    .padding(.bottom, 14)
  }

  private func composerMenu<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
    Menu(content: content) {
      Label(title, systemImage: icon).lineLimit(1).truncationMode(.middle)
    }
    .menuStyle(.borderlessButton)
    .controlSize(.small)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, 9)
    .frame(height: 27)
    .background(.quaternary.opacity(0.7), in: Capsule())
    .contentShape(Capsule())
  }

  private var transcript: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if turns.isEmpty && task == nil {
            Text("Start a conversation").font(.headline)
            ForEach(["Do shorter openings get more replies?", "Which flow gets the most engagement?",
                     "Compare video and image posts", "Does translation order matter?"], id: \.self) { prompt in
              Button { question = prompt } label: {
                HStack {
                  Text(prompt).multilineTextAlignment(.leading)
                  Spacer()
                  Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
                }.padding(12).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
              }.buttonStyle(.plain)
            }
          }
          ForEach(turns) { report in
            message(.user, report.question, id: report.id)
            Label(report.modelName, systemImage: "sparkles").font(.caption.bold()).foregroundStyle(.secondary)
            if let error = report.generationError {
              Text("Showing local analysis. \(error)").font(.caption).foregroundStyle(.orange)
            }
            message(.assistant, report.dashboard?.answer ?? report.findingHeadline, id: report.id)
            Button { activeReport = report } label: {
              VStack(alignment: .leading, spacing: 10) {
                switch report.dashboard?.inline ?? .comparison {
                case .comparison: comparison(report, compact: true)
                case .sample: sample(report)
                case .none: EmptyView()
                }
                Label("View dashboard", systemImage: "chart.bar.xaxis").font(.caption.bold()).foregroundStyle(Color.accentColor)
              }
              .padding(12).frame(maxWidth: .infinity, alignment: .leading)
              .background(.background.secondary, in: .rect(cornerRadius: 12))
              .overlay(RoundedRectangle(cornerRadius: 12).stroke(report.id == activeReport?.id ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.2)))
            }.buttonStyle(.plain)
          }
          if task != nil {
            Text(sending).fontWeight(.medium)
            ProgressView("Analyzing…").controlSize(.small)
          }
          Color.clear.frame(height: 1).id("bottom")
        }
        .padding(16)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { composer }
      .defaultScrollAnchor(.bottom, for: .initialOffset)
      .task(id: turns.last?.id) {
        await Task.yield()
        proxy.scrollTo("bottom", anchor: .bottom)
      }
      .onChange(of: sending) { proxy.scrollTo("bottom", anchor: .bottom) }
    }
  }

  private func message(_ role: AgentRole, _ text: String, id: UUID) -> some View {
    AgentMessageRow(item: .message(AgentMessage(id: id, role: role, blocks: [.text(id: id, text)])))
  }

  @ViewBuilder private var dashboard: some View {
    if let report = activeReport {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Label("Performance dashboard", systemImage: "chart.bar.xaxis").font(.headline).foregroundStyle(.secondary)
          Text(report.dashboard?.title ?? report.question).font(.title.bold())
          Text(report.scopeSummary).foregroundStyle(.secondary)
          sample(report)
          findingCard(report)
          if report.hasSuggestedRevision { suggestedRevisionCard(report) }
          if let next = report.dashboard?.followUp, !next.isEmpty {
            Button(next, systemImage: "arrow.turn.down.left") { question = next }
          }
        }.padding(20)
      }.id(report.id).background(.background.secondary.opacity(0.45))
    } else if studio.analyticsDraft != nil && studio.analyticsPosts.isEmpty {
      ContentUnavailableView("No Published Posts", systemImage: "chart.bar.xaxis",
        description: Text("Choose another draft or All Drafts to compare published posts."))
    } else {
      ContentUnavailableView("Performance dashboard", systemImage: "chart.bar.xaxis",
        description: Text("Ask a question to compare posts 24 hours after publishing and review the evidence here."))
    }
  }

  private func sample(_ report: InsightReport) -> some View {
    HStack(spacing: 10) {
      metric("Comparable", "\(report.comparablePostCount)", .teal)
      metric("Excluded", "\(report.excludedPostCount)", .secondary)
    }
  }

  private func metric(_ label: String, _ value: String, _ color: Color) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      Text(value).font(.title2.bold().monospacedDigit()).foregroundStyle(color)
    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
      .background(color.opacity(0.09), in: .rect(cornerRadius: 12))
  }

  private func comparison(_ report: InsightReport, compact: Bool = false) -> some View {
    let groups = report.comparisons
    let maximum = max(0.001, groups.map(\.medianValue).max() ?? 0)
    let style = compact ? InsightDashboard.Chart.bars : report.dashboard?.chart ?? .bars
    return VStack(alignment: .leading, spacing: 12) {
      if let label = groups.first?.metricLabel { Text(label).font(.caption).foregroundStyle(.secondary) }
      if style == .cards {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 135))]) {
          ForEach(groups) { group in
            metric("\(group.groupName) · \(group.postCount) posts", group.postCount > 0 ? group.formattedValue : "—", .accentColor)
          }
        }
      } else {
        ForEach(groups.prefix(compact ? 3 : groups.count)) { group in
          VStack(spacing: 6) {
            HStack {
              Text(group.groupName)
              Spacer()
              if !compact { Text("\(group.postCount) posts").foregroundStyle(.secondary) }
              Text(group.postCount > 0 ? group.formattedValue : "—").bold().monospacedDigit()
            }.font(compact ? .caption : .callout)
            if style == .bars {
              ProgressView(value: max(0, group.medianValue), total: maximum)
                .tint(group.id == groups.first?.id ? .accentColor : .teal)
            } else { Divider() }
          }
        }
      }
    }
  }

  private func findingCard(_ report: InsightReport) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(report.dashboard?.answer ?? report.findingHeadline).font(.headline).textSelection(.enabled)
      Text(report.findingDetails).font(.callout).foregroundStyle(.secondary)
      comparison(report)
      Divider()
      VStack(alignment: .leading, spacing: 4) {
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

      ViewThatFits(in: .horizontal) {
        HStack { evidenceButtons(report) }
        VStack(alignment: .leading) { evidenceButtons(report) }
      }
    }
    .padding(18)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
  }

  @ViewBuilder private func evidenceButtons(_ report: InsightReport) -> some View {
    Button("View Supporting Posts") { showSupportingPostsSheet = true }
      .buttonStyle(.bordered)
    Button("See Excluded Posts") { showExcludedPostsSheet = true }
      .buttonStyle(.bordered)
      .disabled(report.excludedPostCount == 0)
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

  private func submit() {
    guard task == nil, !question.trimmed.isEmpty else { return }
    if engine == "local" { send() } else { confirmSharing = true }
  }

  private func send() {
    let prompt = question.trimmed
    let conversation = activeReport?.conversationID ?? activeReport?.id ?? UUID()
    let selected = engine
    let name = engineName
    question = ""
    sending = prompt
    task = Task {
      defer { task = nil; sending = "" }
      var generator: (@Sendable (String) async throws -> String)?
      if selected != "local" && selected != "cloud" {
        generator = { input in
          let client = try await FineTextAgents.client(AgentClientID(selected))
          return try await AgentTextSession.chat(client: client, messages: [.init(role: "user", content: input)],
            model: nil, status: "", onStatus: { _ in }, onDelta: { _ in })
        }
      }
      let report = await studio.runInsightQuery(question: prompt, platformFilter: platformFilter,
        daysWindow: daysWindow, modelMode: selected == "local" ? .local : .cloud,
        conversationID: conversation, modelName: name, generator: generator)
      if Task.isCancelled {
        if question.isEmpty { question = prompt }
      } else { activeReport = report }
    }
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
