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
  @State private var client = OAuthAppConfig.xClientID
  @State private var analytics = false
  @State private var working = false

  init(accounts: [PublishingAccount], platform: PublishingPlatform = .threads, onConnect: ((OAuthAuthorizationResult) -> Void)? = nil) {
    self.accounts = accounts
    self.onConnect = onConnect
    _platform = State(initialValue: platform == .youtube ? .threads : platform)
  }

  var body: some View {
    EditorSheet(title: "Connect Account", action: "Connect",
                disabled: working || !health.isPersistent || (platform == .x && client.trimmed.isEmpty),
                save: { working = true }) {
      Picker("Platform", selection: $platform) {
        ForEach(PublishingPlatform.socialPlatforms.filter { $0 != .youtube }) { PlatformLabel(platform: $0).tag($0) }
      }
      if platform == .x {
        TextField("X client ID", text: $client).autocorrectionDisabled().textInputAutocapitalization(.never)
        Text("Callback URL\n\(OAuthAppConfig.callbackURI)").textSelection(.enabled)
      }
      Toggle("Request analytics access", isOn: $analytics)
      Text("Google sign-in requires the Mac app. You can share YouTube posts manually from Composer.")
        .font(.footnote).foregroundStyle(.secondary)
    }
    .disabled(working)
    .interactiveDismissDisabled(working)
    .overlay { if working { ProgressView("Connecting…").padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
    .task(id: working) {
      guard working else { return }
      defer { working = false }
      do {
        if platform == .x { OAuthAppConfig.xClientID = client.trimmed }
        let result = try await SocialOAuthService.authorize(platform: platform, grantAnalytics: analytics)
        try result.validateIdentity(in: accounts)
        if let onConnect {
          onConnect(result)
          return dismiss()
        }
        let account = PublishingAccount(platform: result.platform, handle: result.handle, displayName: result.displayName,
                                        accountKind: result.accountKind, remoteAccountID: result.remoteAccountID,
                                        grantedScopes: result.grantedScopes, publishingPermission: result.publishingPermission,
                                        analyticsPermission: result.analyticsPermission, tokenExpiresAt: result.expiresAt)
        context.insert(account)
        OAuthPKCEHelper.storeTokens(for: account, accessToken: result.accessToken, refreshToken: result.refreshToken)
        let snapshot = PublishingAccountSnapshot(account)
        if feedback.save(context, "Account connected") { dismiss() }
        else { OAuthPKCEHelper.clearTokens(for: snapshot) }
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

  var body: some View {
    List {
      LabeledContent("Platform", value: account.platform.displayName)
      LabeledContent("Handle", value: account.handle)
      LabeledContent("Publishing", value: account.publishingPermission.displayName)
      LabeledContent("Analytics", value: account.analyticsPermission.displayName)
      Button("Disconnect Account", role: .destructive) { removing = true }
    }
    .navigationTitle(account.accountLabel)
    .confirmationDialog("Remove this account and its saved tokens from this device?", isPresented: $removing, titleVisibility: .visible) {
      Button("Disconnect", role: .destructive) {
        let snapshot = PublishingAccountSnapshot(account)
        context.delete(account)
        if feedback.save(context, "Account disconnected") {
          OAuthPKCEHelper.clearTokens(for: snapshot)
          dismiss()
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

  var body: some View {
    List(posts.filter { search.isEmpty || $0.caption.localizedStandardContains(search) ||
      $0.accountHandle.localizedStandardContains(search) || $0.title.localizedStandardContains(search) }) { post in
      NavigationLink {
        List {
          Section(post.accountHandle) {
            Text(post.caption).textSelection(.enabled)
            if let url = BrowserSharePlan.browserURL(post.publishedURL) { Link("Open Post", destination: url) }
            LabeledContent("Published") { Text(post.publishedAt, style: .date) }
            LabeledContent("Flow", value: post.workflowName)
          }
          Section("Analytics") {
            LabeledContent("Access", value: post.analyticsState.displayName)
            if let snapshot = post.latestSnapshot {
              ForEach(MetricKey.nativeKeys(for: post.platform)) { key in
                LabeledContent(key.displayName, value: snapshot.formattedValue(for: key))
              }
            }
          }
        }.navigationTitle(post.platform.displayName)
      } label: {
        VStack(alignment: .leading, spacing: 5) {
          Label(post.accountHandle, systemImage: post.platform.symbolName).font(.headline)
          Text(post.title.isEmpty ? post.caption : post.title).lineLimit(2)
          Text(post.publishedAt, style: .date).font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 4)
      }
    }
    .searchable(text: $search)
    .overlay {
      if posts.isEmpty { ContentUnavailableView("No published posts", systemImage: "checkmark.seal") }
    }
    .refreshable {
      let count = await PerformanceTrackingService(context: context).refreshDuePosts(posts: posts, accounts: accounts, manual: true)
      feedback.show("Refreshed \(count) posts")
    }
  }
}

struct Insights: View {
  @Query(sort: \InsightReport.createdAt, order: .reverse) private var reports: [InsightReport]
  @State private var creating = false

  var body: some View {
    List(reports) { report in
      NavigationLink {
        List {
          Section(report.scopeSummary) {
            Text(report.findingHeadline).font(.headline)
            Text(report.findingDetails)
          }
          ForEach(report.comparisons) { group in
            LabeledContent(group.groupName, value: group.formattedValue)
          }
          Section("Sample") {
            LabeledContent("Comparable posts", value: report.comparablePostCount.formatted())
            LabeledContent("Excluded posts", value: report.excludedPostCount.formatted())
            Text(report.caveatText).font(.footnote).foregroundStyle(.secondary)
          }
        }.navigationTitle(report.question).navigationBarTitleDisplayMode(.inline)
      } label: {
        VStack(alignment: .leading) {
          Text(report.question).font(.headline)
          Text(report.findingHeadline).font(.subheadline).foregroundStyle(.secondary)
        }
      }
    }
    .overlay {
      if reports.isEmpty {
        ContentUnavailableView {
          Label("Compare posts", systemImage: "chart.line.uptrend.xyaxis")
        } description: { Text("Analyze performance at the same time after publication, on this device.") }
        actions: { Button("New Report") { creating = true }.buttonStyle(.borderedProminent) }
      }
    }
    .toolbar { Button("New Report", systemImage: "plus") { creating = true } }
    .sheet(isPresented: $creating) { NewReport() }
  }
}

private struct NewReport: View {
  @Environment(\.modelContext) private var context
  @Environment(\.dismiss) private var dismiss
  @Environment(Feedback.self) private var feedback
  @Query private var posts: [PublishedPost]
  @Query private var flows: [Workflow]
  @State private var question = "How does opening sentence length affect replies?"
  @State private var platform: PublishingPlatform?
  @State private var working = false

  var body: some View {
    EditorSheet(title: "New Report", action: "Analyze", disabled: working || question.trimmed.isEmpty || posts.isEmpty,
                save: { working = true }) {
      TextField("Question", text: $question, axis: .vertical)
      Picker("Platform", selection: $platform) {
        Text("All").tag(nil as PublishingPlatform?)
        ForEach(PublishingPlatform.socialPlatforms) { Text($0.displayName).tag(Optional($0)) }
      }
      if posts.isEmpty { Text("Publish or add a live post in Composer first.") }
    }
    .task(id: working) {
      guard working else { return }
      _ = await InsightsAgentService(context: context).analyze(question: question, posts: posts, workflows: flows,
        platformFilter: platform, modelName: "On device", conversationID: UUID(), history: "")
      if feedback.save(context, "Report created") { dismiss() }
      working = false
    }
  }
}
