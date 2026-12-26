import Charts
import SwiftData
import SwiftUI

struct Accounts: View {
  @Query(sort: \PublishingAccount.connectedAt) private var accounts: [PublishingAccount]
  @State private var adding = false

  var body: some View {
    List(accounts) { account in
      NavigationLink {
        AccountDetail(account: account)
      } label: {
        Label {
          VStack(alignment: .leading) {
            Text(account.accountLabel)
            Text(account.platform.displayName + " · " + (account.isSimulated ? "Demo" : account.publishingPermission.displayName))
              .font(.caption).foregroundStyle(.secondary)
          }
        } icon: { Image(systemName: account.platform.symbolName) }
      }
      .accessibilityIdentifier("account." + account.platformRaw)
    }
    .overlay {
      if accounts.isEmpty {
        ContentUnavailableView("No accounts", systemImage: "person.crop.circle",
                               description: Text("Connect a publishing account or share posts manually from Composer."))
      }
    }
    .toolbar { Button("Connect Account", systemImage: "plus") { adding = true } }
    .sheet(isPresented: $adding) { ConnectAccount(accounts: accounts) }
  }
}

struct ConnectAccount: View {
  let accounts: [PublishingAccount]
  /// The assistant saves the account itself, because its reply waits for the result.
  var onConnect: ((OAuthAuthorizationResult) -> Void)?
  @Environment(\.modelContext) private var context
  @Environment(\.dismiss) private var dismiss
  @Environment(\.storageHealth) private var health
  @Environment(Feedback.self) private var feedback
  @State private var platform: PublishingPlatform
  @State private var signIn = false
  @State private var analytics = false
  @State private var working = false

  init(accounts: [PublishingAccount], platform: PublishingPlatform = .threads, onConnect: ((OAuthAuthorizationResult) -> Void)? = nil) {
    self.accounts = accounts
    self.onConnect = onConnect
    _platform = State(initialValue: platform)
    _analytics = State(initialValue: platform == .flowcyBlog)
  }

  var body: some View {
    EditorSheet(title: "Connect Account", action: "Connect",
                disabled: working || !health.isPersistent,
                save: {
                  if platform == .flowcyBlog && FineTextSession.current != .normal {
                    feedback.show("Sign in with RxLab in your regular FineText workspace.", error: true)
                  } else if platform == .flowcyBlog && !FlowcyAccount.shared.isSignedIn { signIn = true }
                  else { working = true }
                }) {
      Picker("Platform", selection: $platform) {
        ForEach(PublishingPlatform.connectedPlatforms) { PlatformLabel(platform: $0).tag($0) }
      }
      .accessibilityIdentifier("accounts.provider")
      if !platform.isEmail && platform != .medium { Toggle("Request analytics access", isOn: $analytics) }
      Text(
        platform == .flowcyBlog
          ? "Connect with your RxLab admin account to publish blog posts."
          : platform == .medium
            ? "Medium OAuth covers publishing. Log Views, Reads, Claps, and Responses free in Published (plus optional automatic public Claps and Responses updates when enabled on the server)."
            : "FineText keeps your connection encrypted on the server. Sign in to Flowcy first."
      )
        .font(.footnote).foregroundStyle(.secondary)
    }
    .disabled(working)
    .interactiveDismissDisabled(working)
    .onChange(of: platform) { _, value in analytics = value == .flowcyBlog }
    .sheet(isPresented: $signIn) { FlowcySignIn { working = true } }
    .overlay { if working { ProgressView("Connecting…").padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
    .task(id: working) {
      guard working else { return }
      defer { working = false }
      do {
        let result = try await SocialOAuthService.authorize(platform: platform, accounts: accounts, grantAnalytics: analytics)
        if let onConnect {
          onConnect(result)
          return dismiss()
        }
        let account = PublishingAccount(platform: result.platform, handle: result.handle, displayName: result.displayName,
                                        accountKind: result.accountKind, remoteAccountID: result.remoteAccountID,
                                        grantedScopes: result.grantedScopes, publishingPermission: result.publishingPermission,
                                        analyticsPermission: result.analyticsPermission)
        context.insert(account)
        if feedback.save(context, "Account connected") { dismiss() }
      } catch SocialOAuthError.userCancelled {
        return
      } catch { feedback.show(error.localizedDescription, error: true) }
    }
  }
}

private struct AccountDetail: View {
  let account: PublishingAccount
  @Environment(\.modelContext) private var context
  @Environment(\.dismiss) private var dismiss
  @Environment(Feedback.self) private var feedback
  @State private var removing = false
  @State private var working = false

  var body: some View {
    List {
      LabeledContent("Platform", value: account.platform.displayName)
      LabeledContent("Handle", value: account.handle)
      LabeledContent("Publishing", value: account.publishingPermission.displayName)
      LabeledContent("Analytics", value: account.analyticsPermission.displayName)
      if !account.isSimulated {
        Button("Renew Access") {
          working = true
          Task {
            defer { working = false }
            do {
              try await SocialOAuthService.renew(account, in: [account])
              feedback.save(context, "Access renewed")
            } catch SocialOAuthError.userCancelled {
              return
            } catch { feedback.show(error.localizedDescription, error: true) }
          }
        }
      }
      Button("Disconnect Account", role: .destructive) { removing = true }
    }
    .navigationTitle(account.accountLabel)
    .disabled(working)
    .overlay { if working { ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
    .confirmationDialog("Remove this server connection and stop scheduled tracking on all devices?", isPresented: $removing, titleVisibility: .visible) {
      Button("Disconnect", role: .destructive) {
        working = true
        Task {
          defer { working = false }
          do {
            let posts = try StudioPersistence.posts(in: context, session: .current)
            try await PerformanceTrackingService.stopSchedules(for: account, posts: posts)
            try await SocialOAuthService.disconnect(account)
            context.delete(account)
            if feedback.save(context, "Account disconnected") {
              dismiss()
            }
          } catch { feedback.show(error.localizedDescription, error: true) }
        }
      }
    }
  }
}

struct PublishedList: View {
  @Environment(\.modelContext) private var context
  @Environment(Feedback.self) private var feedback
  @Environment(MobileStudio.self) private var studio
  @Query(sort: \PublishedPost.publishedAt, order: .reverse) private var posts: [PublishedPost]
  @Query private var accounts: [PublishingAccount]
  @State private var search = ""
  @State private var addingLink = false
  @State private var showsSettings = false
  @State private var refreshRequest = RefreshConfirmation()
  @State private var recording: AudienceAction?
  @State private var editingPost: PublishedPost?

  var body: some View {
    List(posts.filter { search.isEmpty || $0.caption.localizedStandardContains(search) ||
      $0.accountHandle.localizedStandardContains(search) || $0.title.localizedStandardContains(search) }) { post in
      NavigationLink {
        List {
          Section(post.accountHandle) {
            Text(post.caption.isEmpty ? post.title : post.caption).textSelection(.enabled)
            if post.platform == .flowcyBlog { BlogUpdate(post: post) }
            if let url = BrowserSharePlan.browserURL(post.publishedURL) { Link("Open Post", destination: url) }
            LabeledContent("Published") { Text(post.publishedAt, style: .date) }
            LabeledContent("Flow", value: post.workflowName)
            if let id = post.draftID, !post.platform.isEmail {
              DraftReportButton(draftID: id) { showsSettings = true }
            }
          }
          if post.platform == .medium {
            let account = accounts.first { $0.id == post.accountID && $0.platform == post.platform }
            let resolved = post.resolvedMediumStats()
            if let status = post.mediumPublishStatus, status != "public" {
              Section {
                Label(status == "draft" ? "Draft on Medium" : "Unlisted on Medium", systemImage: "doc.text")
                  .foregroundStyle(.orange)
              }
            }
            Section("Tracking") {
              PostTrackingCard(post: post, account: account, onChooseAccount: { editingPost = post }, onReconnect: { studio.destination = .accounts })
            }
            Section {
              ForEach(MediumStatsResolver.supportedKeys) { key in
                let m = resolved.measurement(for: key)
                LabeledContent {
                  VStack(alignment: .trailing, spacing: 2) {
                    Text(m.map { $0.value.formatted() } ?? "—").monospacedDigit()
                    if let m {
                      Text("\(m.source.displayName) · \(m.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2).foregroundStyle(.secondary)
                    }
                  }
                } label: {
                  Text(key.displayName(for: .medium))
                }
              }
              LabeledContent("Read Ratio", value: resolved.readRatio.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—")
              Link("Open Medium Stats", destination: MediumPublishingConnector.statsURL)
              Button("Log Stats (Free)", systemImage: "plus") { recording = AudienceAction(post: post) }
              if !post.manualCounts.isEmpty {
                Button("Edit Stats", systemImage: "pencil.line") { recording = AudienceAction(post: post, editing: true) }
              }
            } header: {
              Text("Medium Stats")
            }
          } else if let metric = post.manualAudienceMetric {
            Section("Manual tracking") {
              LabeledContent(metric.displayName, value: post.latestSnapshot?.formattedValue(for: metric) ?? "—")
              Button("Record \(metric.displayName)", systemImage: "plus") { recording = AudienceAction(post: post) }
              if !post.manualCounts.isEmpty {
                Button("Edit \(metric.displayName)", systemImage: "pencil.line") { recording = AudienceAction(post: post, editing: true) }
              }
              if !post.snapshots.isEmpty {
                Chart(post.sortedSnapshots) { snapshot in
                  if let value = snapshot.value(for: metric) {
                    LineMark(x: .value("Date", snapshot.capturedAt), y: .value(metric.displayName, value))
                      .symbol(.circle)
                  }
                }.frame(height: 160)
              }
            }
          } else {
            let account = accounts.first { $0.id == post.accountID && $0.platform == post.platform }
            Section("Tracking") {
              PostTrackingCard(post: post, account: account, onChooseAccount: { editingPost = post }, onReconnect: { studio.destination = .accounts })
            }
            if let snapshot = post.latestSnapshot {
              let platformSnapshot = snapshot.manualEntryID == nil ? snapshot : post.sortedSnapshots.last { !$0.isGap && $0.manualEntryID == nil }
              Section {
                ForEach(MetricKey.nativeKeys(for: post.platform)) { key in
                  let measurement = key == post.audienceMetric ? snapshot : platformSnapshot
                  LabeledContent(key.displayName, value: measurement?.formattedValue(for: key) ?? "—")
                }
                if snapshot.manualEntryID != nil, let metric = post.audienceMetric {
                  Button("Edit \(metric.displayName)", systemImage: "pencil.line") { recording = AudienceAction(post: post, editing: true) }
                }
              } header: { Text("Numbers") } footer: {
                if snapshot.manualEntryID != nil, let metric = post.audienceMetric {
                  Text("Manual \(metric.displayName.lowercased())" + (platformSnapshot.map { " · Other metrics from \($0.capturedAt.formatted())" } ?? ""))
                }
              }
            }
          }
          if !post.platform.isEmail {
            Section { PostReportSection(subject: .post(post.id)) { showsSettings = true } }
          }
        }
        .buttonStyle(.borderless)
        .sheet(isPresented: $showsSettings) { MobileSettings() }
        .navigationTitle(post.platform.displayName)
      } label: {
        VStack(alignment: .leading, spacing: 5) {
          Label(post.accountHandle, systemImage: post.platform.symbolName).font(.headline)
          Text(post.title.isEmpty ? post.caption : post.title).lineLimit(2)
          Text(post.publishedAt, style: .date).font(.caption).foregroundStyle(.secondary)
          if let status = post.trackingStatus(account: accounts.first { $0.id == post.accountID && $0.platform == post.platform }) {
            PostTrackingLabel(status: status)
          }
        }.padding(.vertical, 4)
      }
      .accessibilityIdentifier("published.post.\(post.remotePostID)")
      .contextMenu {
        AudienceMenu(post: post, action: $recording)
        if post.canEditTrackingAccount {
          Button("Edit…", systemImage: "pencil") { editingPost = post }
        }
      }
    }
    .sensoryFeedback(.selection, trigger: recording?.id)
    .sheet(item: $recording) { action in
      RecordAudienceSheet(action: action) { feedback.show(action.editing ? "Count updated" : "Count saved") }
    }
    .sensoryFeedback(.selection, trigger: editingPost?.id)
    .sheet(item: $editingPost) { post in
      EditPublishedPostSheet(post: post) { feedback.show("Analytics account updated") }
    }
    .toolbar {
      TopUpButton()
      Button("Add Link", systemImage: "link.badge.plus") { addingLink = true }
        .accessibilityIdentifier("published.addLink")
    }
    .sensoryFeedback(.selection, trigger: addingLink)
    .confirmRefresh(refreshRequest, writesReports: studio.reportAuthor != nil)
    .sheet(isPresented: $addingLink) {
      PublishedLinkSheet { _ in
        search = ""
        feedback.show("Added to Published")
      }
    }
    .searchable(text: $search)
    .overlay {
      if posts.isEmpty { ContentUnavailableView("No published posts", systemImage: "checkmark.seal") }
    }
    .refreshable {
      await MainActor.run {
        refreshRequest.ask(posts, accounts: accounts) {
          Task {
            let service = PerformanceTrackingService(context: context)
            let count = await service.refreshDuePosts(posts: posts, accounts: accounts, manual: true)
            studio.writeReports(for: service.refreshedPosts)
            if let error = service.lastError { feedback.show(error, error: true); return }
            let paused = posts.count(where: \.isTrackingPaused)
            feedback.show("Refreshed \(count) post\(count == 1 ? "" : "s")\(paused == 0 ? "" : ", \(paused) paused")")
          }
        }
      }
    }
  }
}
