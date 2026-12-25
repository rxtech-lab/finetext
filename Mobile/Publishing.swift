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
  @State private var analytics = false
  @State private var working = false

  init(accounts: [PublishingAccount], platform: PublishingPlatform = .threads, onConnect: ((OAuthAuthorizationResult) -> Void)? = nil) {
    self.accounts = accounts
    self.onConnect = onConnect
    _platform = State(initialValue: platform)
  }

  var body: some View {
    EditorSheet(title: "Connect Account", action: "Connect",
                disabled: working || !health.isPersistent,
                save: { working = true }) {
      Picker("Platform", selection: $platform) {
        ForEach(PublishingPlatform.connectedPlatforms) { PlatformLabel(platform: $0).tag($0) }
      }
      .accessibilityIdentifier("accounts.provider")
      if !platform.isEmail { Toggle("Request analytics access", isOn: $analytics) }
      Text("FineText keeps your connection encrypted on the server. Sign in to Flowcy first.")
        .font(.footnote).foregroundStyle(.secondary)
    }
    .disabled(working)
    .interactiveDismissDisabled(working)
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
  @Query(sort: \PublishedPost.publishedAt, order: .reverse) private var posts: [PublishedPost]
  @Query private var accounts: [PublishingAccount]
  @State private var search = ""
  @State private var addingLink = false
  @State private var refreshRequest = RefreshConfirmation()
  @State private var recording: PublishedPost?

  var body: some View {
    List(posts.filter { search.isEmpty || $0.caption.localizedStandardContains(search) ||
      $0.accountHandle.localizedStandardContains(search) || $0.title.localizedStandardContains(search) }) { post in
      NavigationLink {
        List {
          Section(post.accountHandle) {
            Text(post.caption.isEmpty ? post.title : post.caption).textSelection(.enabled)
            if let url = BrowserSharePlan.browserURL(post.publishedURL) { Link("Open Post", destination: url) }
            LabeledContent("Published") { Text(post.publishedAt, style: .date) }
            LabeledContent("Flow", value: post.workflowName)
          }
          if let metric = post.manualAudienceMetric {
            Section("Manual tracking") {
              LabeledContent(metric.displayName, value: post.latestSnapshot?.formattedValue(for: metric) ?? "—")
              if !post.snapshots.isEmpty {
                Chart(post.sortedSnapshots) { snapshot in
                  if let value = snapshot.value(for: metric) {
                    LineMark(x: .value("Date", snapshot.capturedAt), y: .value(metric.displayName, value))
                      .symbol(.circle)
                  }
                }.frame(height: 160)
              }
              Button("Record \(metric.displayName)", systemImage: "plus") { recording = post }
            }
          } else {
            Section {
              LabeledContent("Access", value: post.analyticsState.displayName)
              if let snapshot = post.latestSnapshot {
                ForEach(MetricKey.nativeKeys(for: post.platform)) { key in
                  LabeledContent(key.displayName, value: snapshot.formattedValue(for: key))
                }
              }
              if let account = accounts.first(where: { $0.id == post.accountID }) {
                ServerTrackingButton(post: post, account: account)
              }
              if post.canPauseTracking {
                let paused = post.isTrackingPaused
                Button(paused ? "Resume Tracking" : "Pause Tracking", systemImage: paused ? "play" : "pause") {
                  Task { await setTrackingPaused(!paused, for: post) }
                }
                .accessibilityIdentifier("published.tracking")
              }
            } header: {
              Text("Analytics")
            } footer: {
              if post.isTrackingPaused { Text(post.trackingPauseReason) }
            }
          }
        }
        .navigationTitle(post.platform.displayName)
        .sheet(item: $recording) { item in
          RecordAudienceSheet(post: item) { feedback.show("Count saved") }
        }
        .sensoryFeedback(.selection, trigger: recording?.id)
      } label: {
        VStack(alignment: .leading, spacing: 5) {
          Label(post.accountHandle, systemImage: post.platform.symbolName).font(.headline)
          Text(post.title.isEmpty ? post.caption : post.title).lineLimit(2)
          HStack(spacing: 4) {
            Text(post.publishedAt, style: .date)
            if post.isTrackingPaused { Text("· Paused") }
          }.font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
      }
      .accessibilityIdentifier("published.post.\(post.remotePostID)")
    }
    .toolbar {
      TopUpButton()
      Button("Add Link", systemImage: "link.badge.plus") { addingLink = true }
        .accessibilityIdentifier("published.addLink")
    }
    .sensoryFeedback(.selection, trigger: addingLink)
    .confirmRefresh(refreshRequest)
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
            if let error = service.lastError { feedback.show(error, error: true); return }
            let paused = posts.count(where: \.isTrackingPaused)
            feedback.show("Refreshed \(count) post\(count == 1 ? "" : "s")\(paused == 0 ? "" : ", \(paused) paused")")
          }
        }
      }
    }
  }

  private func setTrackingPaused(_ paused: Bool, for post: PublishedPost) async {
    do {
      if paused { try await PerformanceTrackingService.stop(post) }
      try PerformanceTrackingService(context: context).setTrackingPaused(paused, for: post)
      feedback.show(paused ? "Tracking paused" : "Tracking resumed", symbol: paused ? "pause.circle.fill" : "play.circle.fill")
    } catch {
      feedback.show(error.localizedDescription, error: true)
    }
  }
}
