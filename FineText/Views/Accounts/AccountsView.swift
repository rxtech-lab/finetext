import SwiftUI

struct AccountsView: View {
  private enum Filter: String, CaseIterable {
    case all = "All", live = "Live", demo = "Demo"

    func includes(_ account: PublishingAccount) -> Bool {
      self == .all || account.isSimulated == (self == .demo)
    }
  }

  @Environment(StudioController.self) private var studio
  @State private var filter = Filter.all
  @State private var showConnectSheet = false
  @State private var selectedAccount: PublishingAccount?
  @State private var renewingAccountID: UUID?

  var body: some View {
    let accounts = studio.accounts.filter(filter.includes)
    VStack(spacing: 18) {
      HStack(spacing: 12) {
        Picker("Accounts", selection: $filter) {
          ForEach(Filter.allCases, id: \.self) { option in
            Text("\(option.rawValue)  \(studio.accounts.filter(option.includes).count)").tag(option)
          }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()

        Spacer()

        Button {
          showConnectSheet = true
        } label: {
          Label("Connect Account", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
      }
      .controlSize(.large)

      if accounts.isEmpty {
        ContentUnavailableView(
          filter == .demo ? "No Demo Accounts" : "No Accounts Connected",
          systemImage: "person.crop.circle",
          description: Text(filter == .demo
            ? "Switch to All to see your connected accounts."
            : "Choose Connect Account to start publishing and tracking analytics.")
        )
      } else {
        GeometryReader { geometry in
          // Reserve room for the handle before expanding the status columns.
          let extra = min(50, max(0, (geometry.size.width - 740) / 4))
          ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
              GridRow {
                Text("Account").frame(maxWidth: .infinity, alignment: .leading)
                Text("Publishing").frame(width: 110 + extra, alignment: .leading)
                Text("Analytics").frame(width: 90 + extra, alignment: .leading)
                Text("Refresh").frame(width: 90 + extra * 0.7, alignment: .leading)
                Color.clear.frame(width: 90, height: 1).gridColumnAlignment(.trailing)
              }
              .font(.subheadline.weight(.medium))
              .foregroundStyle(.secondary)
              .padding(.vertical, 12)

              ForEach(accounts) { account in
                Divider().gridCellUnsizedAxes(.horizontal)
                accountRow(account)
              }
            }
            .padding(.horizontal, 18)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator.opacity(0.6)))
          }
        }
      }
    }
    .padding(22)
    .frame(maxWidth: 1150, maxHeight: .infinity, alignment: .top)
    .sheet(item: $selectedAccount) { account in
      AccountSettingsSheet(account: account)
    }
    #if DEBUG
    .onAppear {
      if FineTextSession.current == .demo && CommandLine.arguments.contains("-FineTextConnectPreview") {
        showConnectSheet = true
      }
    }
    #endif
    .sheet(isPresented: $showConnectSheet) {
      ConnectAccountSheet { result, alias in
        let account = PublishingAccount(
          platform: result.platform,
          handle: result.handle,
          displayName: result.displayName,
          alias: alias,
          accountKind: result.accountKind,
          remoteAccountID: result.remoteAccountID,
          grantedScopes: result.grantedScopes,
          publishingPermission: result.publishingPermission,
          analyticsPermission: result.analyticsPermission,
          isSimulated: false
        )
        account.lastVerifiedAt = .now
        studio.context.insert(account)
        do {
          try studio.context.save()
          studio.reloadAll()
          if filter == .demo { filter = .all }
          studio.showOverlay("Connected \(account.platform.displayName) (\(account.handle))", symbol: "checkmark.circle")
        } catch {
          studio.context.delete(account)
          studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
        }
      }
    }
  }

  private func accountRow(_ account: PublishingAccount) -> some View {
    let publishing = account.publishingPermission
    let analytics = account.analyticsPermission
    return GridRow {
      Button {
        selectedAccount = account
      } label: {
        AccountIdentity(account: account)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(renewingAccountID == account.id)

      permission(publishing.displayName, active: publishing.canDirectPublish, warning: !publishing.canDirectPublish)
      if account.platform.isEmail {
        Text("—").font(.callout).foregroundStyle(.secondary)
        Text("—").font(.callout).foregroundStyle(.secondary)
      } else {
        permission(analytics.displayName, active: analytics.canCollectAnalytics, warning: analytics == .expired || analytics == .revoked)

        VStack(alignment: .leading, spacing: 4) {
          Text(account.refreshPolicy.displayName)
            .foregroundStyle(account.refreshPolicy == .off ? .secondary : .primary)
          if account.isMetered {
            Text("\(account.monthlyRequestsUsed) / \(account.monthlyRequestBudget) used")
              .font(.caption.monospacedDigit())
              .foregroundStyle(account.isBudgetExhausted ? Color.orange : .secondary)
          }
        }
      }

      HStack(spacing: 10) {
        if !account.isSimulated {
          Button("Renew") {
            Task { await renewAccount(account) }
          }
          .controlSize(.small)
          .disabled(renewingAccountID != nil)
        }
        Button {
          selectedAccount = account
        } label: {
          Image(systemName: "slider.horizontal.3")
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("Manage \(account.platform.displayName) account")
        .accessibilityLabel("Manage \(account.platform.displayName) \(account.handle)")
        .disabled(renewingAccountID == account.id)
      }
    }
    .padding(.vertical, 14)
  }

  private func permission(_ title: String, active: Bool, warning: Bool) -> some View {
    HStack(spacing: 6) {
      Image(systemName: active ? "checkmark.circle.fill" : warning ? "exclamationmark.triangle.fill" : "minus.circle")
        .foregroundStyle(active ? Color.green : warning ? .orange : .secondary)
      Text(title).foregroundStyle(active || warning ? .primary : .secondary)
    }
    .font(.callout)
  }

  private func renewAccount(_ account: PublishingAccount) async {
    renewingAccountID = account.id
    defer { renewingAccountID = nil }
    studio.showOverlay("Renewing \(account.platform.displayName) access…", symbol: "arrow.clockwise", isWorking: true)
    do {
      try await SocialOAuthService.renew(account, in: studio.accounts)
      try studio.context.save()
      studio.reloadAll()
      studio.showOverlay("Renewed \(account.platform.displayName) OAuth authorization", symbol: "checkmark.seal.fill")
    } catch SocialOAuthError.userCancelled {
      studio.clearOverlay()
    } catch {
      studio.showOverlay("Renew failed: \(error.localizedDescription)", symbol: "exclamationmark.triangle.fill", isError: true)
    }
  }
}

private struct PlatformIcon: View {
  let platform: PublishingPlatform

  private var tint: Color {
    switch platform {
    case .x, .threads, .medium: .primary
    case .instagram: .pink
    case .facebook: .blue
    case .linkedin: .indigo
    case .youtube: .red
    case .flowcyBlog: .green
    case .tiktok: .teal
    case .gmail: .red
    case .outlook: .blue
    case .custom: .secondary
    }
  }

  var body: some View {
    Image(systemName: platform.symbolName)
      .font(.system(size: 17, weight: .medium))
      .foregroundStyle(tint)
      .frame(width: 36, height: 36)
      .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
      .accessibilityHidden(true)
  }
}

private struct AccountIdentity: View {
  let account: PublishingAccount

  var body: some View {
    HStack(spacing: 12) {
      PlatformIcon(platform: account.platform)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 7) {
          Text(account.accountLabel).font(.headline).lineLimit(1).truncationMode(.middle)
          Text(account.isSimulated ? "Demo" : "Live")
            .font(.caption.weight(.medium))
            .foregroundStyle(account.isSimulated ? Color.secondary : .green)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((account.isSimulated ? Color.secondary : .green).opacity(0.12), in: Capsule())
            .fixedSize()
        }
        Text("\(account.platform.displayName) · \(account.accountKind)")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .help(account.accountLabel)
  }
}

private struct AccountSettingsSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let account: PublishingAccount
  @State private var alias: String
  @State private var policy: AnalyticsRefreshPolicy
  @State private var budget: Int
  @State private var confirmDisconnect = false
  @State private var errorMessage: String?

  init(account: PublishingAccount) {
    self.account = account
    _alias = State(initialValue: account.alias ?? "")
    _policy = State(initialValue: account.refreshPolicy)
    _budget = State(initialValue: account.monthlyRequestBudget)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        AccountIdentity(account: account)
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(20)
      Divider()
      Form {
        TextField("Alias", text: $alias, prompt: Text("Optional, only visible in FineText"))
        Section("Permissions") {
          LabeledContent(account.platform.isEmail ? "Send Email" : "Publishing", value: account.publishingPermission.displayName)
          if !account.platform.isEmail {
            LabeledContent("Analytics", value: account.analyticsPermission.displayName)
          }
        }
        if !account.platform.isEmail {
          Section("Analytics refresh") {
            Picker("Schedule", selection: $policy) {
              ForEach(AnalyticsRefreshPolicy.allCases) { policy in
                Text(policy.displayName).tag(policy)
              }
            }
            Text("Set up paid refreshes from Server Tracking on each published post. Changing the schedule or budget stops existing schedules.").font(.caption).foregroundStyle(.secondary)
            if account.isMetered {
              Picker("Monthly request limit", selection: $budget) {
                ForEach([100, 250, 500, 1000], id: \.self) { limit in
                  Text("\(limit) requests").tag(limit)
                }
              }
              ProgressView(value: Double(min(account.monthlyRequestsUsed, budget)), total: Double(budget)) {
                Text("\(account.monthlyRequestsUsed) of \(budget) requests used")
              }
              .font(.callout)
              .tint(account.monthlyRequestsUsed >= budget ? .orange : .accentColor)
              Text("Automatic refresh pauses at the limit. You can still refresh manually.")
                .font(.callout)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
      .formStyle(.grouped)
      Divider()
      HStack {
        Button("Disconnect…", role: .destructive) { confirmDisconnect = true }
          .confirmationDialog("Disconnect \(account.handle) from \(account.platform.displayName)?",
                              isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await disconnect() } }
          } message: {
            Text("FineText will delete this connection from the server and stop its scheduled tracking on all devices. Drafts and historical metrics stay on this Mac.")
          }
        Spacer()
        Button("Save Changes") { Task { await save() } }
          .keyboardShortcut(.defaultAction)
          .disabled(alias.trimmed == (account.alias ?? "") && policy == account.refreshPolicy && budget == account.monthlyRequestBudget)
      }
      .padding(16)
    }
    .frame(width: 510, height: 575)
    .alert("Account update failed", isPresented: Binding(
      get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
    )) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(errorMessage ?? "")
    }
  }

  private func save() async {
    do {
      if policy != account.refreshPolicy || budget != account.monthlyRequestBudget {
        try await PerformanceTrackingService.stopSchedules(for: account, posts: studio.publishedPosts)
      }
      try studio.context.save()
      try studio.context.transaction {
        account.alias = alias.trimmed.isEmpty ? nil : alias.trimmed
        account.refreshPolicy = policy
        account.autoRefreshEnabled = policy == .auto || policy == .interval6h
        account.monthlyRequestBudget = budget
      }
      dismiss()
      studio.showOverlay("Saved account settings for \(account.handle)", symbol: "checkmark.circle")
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  private func disconnect() async {
    let snapshot = PublishingAccountSnapshot(account)
    do {
      try studio.context.save()
      try await PerformanceTrackingService.stopSchedules(for: account, posts: studio.publishedPosts)
      try await SocialOAuthService.disconnect(account)
      try studio.context.transaction { studio.context.delete(account) }
      dismiss()
      studio.reloadAll()
      studio.showOverlay("Disconnected \(snapshot.handle) from \(snapshot.platform.displayName)", symbol: "key.slash")
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}

/// Full-height macOS sheet for connecting a platform account through the FineText server.
struct ConnectAccountSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  @State private var platform: PublishingPlatform
  @State private var alias: String
  @State private var grantPublishing = true
  @State private var grantAnalytics = true
  @State private var signIn = false
  @State private var isAuthorizing = false
  @State private var errorMessage: String?

  let onConnect: (OAuthAuthorizationResult, String?) -> Void

  init(
    initialPlatform: PublishingPlatform = .x,
    initialAlias: String = "",
    onConnect: @escaping (OAuthAuthorizationResult, String?) -> Void
  ) {
    _platform = State(initialValue: initialPlatform)
    _alias = State(initialValue: initialAlias)
    self.onConnect = onConnect
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Connect Account")
          .font(.headline)
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(18)

      Divider()

      Form {
        Picker("Platform", selection: $platform) {
          ForEach(PublishingPlatform.connectedPlatforms) { p in
            Label(p.displayName, systemImage: p.symbolName).tag(p)
          }
        }

        Section {
          TextField("Alias", text: $alias, prompt: Text(platform.isEmail ? "e.g. Work or Personal" : "e.g. Studio or Personal"))
        } footer: {
          Text("Optional. Only visible in FineText. You can connect multiple accounts on the same platform.")
        }

        Section {
          if platform.isEmail {
            Toggle("Send Email", isOn: $grantPublishing)
          } else {
            Toggle("Direct Publishing", isOn: $grantPublishing)
            if platform == .medium {
              VStack(alignment: .leading, spacing: 4) {
                Toggle("Analytics & Insights", isOn: .constant(false))
                  .disabled(true)
                Text("Medium has no public stats API — log Views, Reads, Claps, and Responses free in Published (plus optional automatic public Claps and Responses updates when enabled on the server).")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            } else {
              Toggle("Analytics & Insights", isOn: $grantAnalytics)
            }
          }
        } header: {
          Text("Requested Permissions")
        }

        Section {
          Label(platform == .flowcyBlog ? "Connect with your RxLab admin account. The blog uses your FineText sign-in." : "FineText keeps your connection encrypted on the server. Sign in to Flowcy first.", systemImage: "lock.shield")
            .font(.callout).foregroundStyle(.secondary)
        }

        if let errorMessage {
          Section {
            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
              .font(.caption)
              .foregroundStyle(.red)
          }
        }
      }
      .formStyle(.grouped)

      Divider()

      HStack {
        Spacer()

        Button {
          Task { await startAuthorization() }
        } label: {
          Text("Authorize with \(platform.displayName)")
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(!grantPublishing && (platform.isEmail || platform == .medium || !grantAnalytics))
      }
      .padding(16)
    }
    .frame(width: 500)
    .frame(minHeight: 550, maxHeight: .infinity)
    .sheet(isPresented: $signIn) { FlowcySignInSheet { Task { await startAuthorization() } } }
    .disabled(isAuthorizing)
    .interactiveDismissDisabled(isAuthorizing)
    .onChange(of: platform) { errorMessage = nil }
    .overlay(alignment: .bottom) {
      if isAuthorizing {
        ProgressView("Connecting…").padding().background(.regularMaterial, in: .rect(cornerRadius: 12)).padding(.bottom, 70)
      } else if let overlay = studio.actionOverlay {
        ActionStatusOverlayView(overlay: overlay).padding(.bottom, 70)
      }
    }
  }

  private func startAuthorization() async {
    if platform == .flowcyBlog && !FlowcyAccount.shared.isSignedIn {
      guard FineTextSession.current == .normal, FlowcyAccount.shared.isConfigured else {
        errorMessage = "Sign in with RxLab in your regular FineText workspace."
        return
      }
      signIn = true
      return
    }
    isAuthorizing = true
    errorMessage = nil
    defer { isAuthorizing = false }
    do {
      let result = try await SocialOAuthService.authorize(
        platform: platform, accounts: studio.accounts,
        grantPublishing: grantPublishing,
        grantAnalytics: (platform.isEmail || platform == .medium) ? false : grantAnalytics
      )
      onConnect(result, alias.trimmed.isEmpty ? nil : alias.trimmed)
      dismiss()
    } catch SocialOAuthError.userCancelled {
      // Cancelled cleanly
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}
