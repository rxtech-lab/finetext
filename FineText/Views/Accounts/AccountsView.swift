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
  @State private var showSetupSheet = false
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
          showSetupSheet = true
        } label: {
          Label("API Setup", systemImage: "key")
        }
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
    .sheet(isPresented: $showSetupSheet) {
      APISetupSheet()
    }
    .sheet(item: $selectedAccount) { account in
      AccountSettingsSheet(account: account)
    }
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
          tokenExpiresAt: result.expiresAt,
          isSimulated: false
        )
        account.lastVerifiedAt = .now
        studio.context.insert(account)
        do {
          try studio.context.save()
          OAuthPKCEHelper.storeTokens(
            for: account,
            accessToken: result.accessToken,
            refreshToken: result.refreshToken
          )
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
        if !account.isSimulated && (publishing == .expired || analytics == .expired) {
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
      let result = try await SocialOAuthService.authorize(
        platform: account.platform,
        grantPublishing: true,
        grantAnalytics: !account.platform.isEmail
      )
      try result.validateIdentity(in: studio.accounts, renewing: account)
      account.handle = result.handle
      account.displayName = result.displayName
      account.accountKind = result.accountKind
      account.grantedScopes = result.grantedScopes
      account.publishingPermission = result.publishingPermission
      account.analyticsPermission = result.analyticsPermission
      account.tokenExpiresAt = result.expiresAt
      account.isSimulated = false
      account.lastVerifiedAt = .now
      OAuthPKCEHelper.storeTokens(
        for: account,
        accessToken: result.accessToken,
        refreshToken: result.refreshToken
      )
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
    case .x, .threads: .primary
    case .instagram: .pink
    case .facebook: .blue
    case .linkedin: .indigo
    case .youtube: .red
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
            Button("Disconnect", role: .destructive) { disconnect() }
          } message: {
            Text("FineText will remove the OAuth tokens from Keychain. Drafts and permitted historical metrics will stay on this Mac.")
          }
        Spacer()
        Button("Save Changes") { save() }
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

  private func save() {
    do {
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

  private func disconnect() {
    let snapshot = PublishingAccountSnapshot(account)
    do {
      try studio.context.save()
      try studio.context.transaction { studio.context.delete(account) }
      if !snapshot.isSimulated { OAuthPKCEHelper.clearTokens(for: snapshot) }
      dismiss()
      studio.reloadAll()
      studio.showOverlay("Disconnected \(snapshot.handle) from \(snapshot.platform.displayName)", symbol: "key.slash")
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}

/// Full-height macOS sheet for connecting a platform account via live OAuth 2.0 PKCE.
struct ConnectAccountSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  @State private var platform: PublishingPlatform
  @State private var alias: String
  @State private var grantPublishing = true
  @State private var grantAnalytics = true
  @State private var isAuthorizing = false
  @State private var errorMessage: String?

  @State private var showSetupSheet = false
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

  private var isMissingDirectClientID: Bool {
    switch platform {
    case .x: OAuthAppConfig.xClientID.isEmpty
    case .youtube: OAuthAppConfig.youtubeClientID.isEmpty
    case .gmail: OAuthAppConfig.gmailClientID.isEmpty
    case .outlook: OAuthAppConfig.outlookClientID.isEmpty
    default: false
    }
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

        Section("Requested Permissions") {
          if platform.isEmail {
            Toggle("Send Email", isOn: $grantPublishing)
          } else {
            Toggle("Direct Publishing", isOn: $grantPublishing)
            Toggle("Analytics & Insights", isOn: $grantAnalytics)
          }
        }

        if isMissingDirectClientID {
          Section {
            Label("Add the \(platform.displayName) client ID in API Setup to continue.", systemImage: "key")
              .foregroundStyle(.secondary)
          }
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
        Button("API Setup…") {
          showSetupSheet = true
        }
        .buttonStyle(.bordered)

        Spacer()

        Button {
          Task { await startAuthorization() }
        } label: {
          if isAuthorizing {
            HStack(spacing: 6) {
              ProgressView().controlSize(.small)
              Text("Authorizing…")
            }
          } else {
            Text("Authorize with \(platform.displayName)")
          }
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(isAuthorizing || isMissingDirectClientID)
      }
      .padding(16)
    }
    .frame(width: 500, height: 550)
    .onChange(of: platform) { errorMessage = nil }
    .sheet(isPresented: $showSetupSheet) {
      APISetupSheet()
    }
    .overlay(alignment: .bottom) {
      if let overlay = studio.actionOverlay {
        ActionStatusOverlayView(overlay: overlay).padding(.bottom, 70)
      }
    }
  }

  private func startAuthorization() async {
    isAuthorizing = true
    errorMessage = nil
    defer { isAuthorizing = false }
    do {
      let result = try await SocialOAuthService.authorize(
        platform: platform,
        grantPublishing: grantPublishing,
        grantAnalytics: platform.isEmail ? false : grantAnalytics
      )
      try result.validateIdentity(in: studio.accounts)
      onConnect(result, alias.trimmed.isEmpty ? nil : alias.trimmed)
      dismiss()
    } catch SocialOAuthError.userCancelled {
      // Cancelled cleanly
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}

private struct APISetupSheet: View {
  private enum Page { case credentials, documentation }

  @Environment(\.dismiss) private var dismiss
  @Environment(StudioController.self) private var studio
  @State private var page = Page.credentials
  @State private var xClientID = OAuthAppConfig.xClientID
  @State private var youtubeClientID = OAuthAppConfig.youtubeClientID
  @State private var youtubeClientSecret = OAuthAppConfig.youtubeClientSecret
  @State private var gmailClientID = OAuthAppConfig.gmailClientID
  @State private var gmailClientSecret = OAuthAppConfig.gmailClientSecret
  @State private var outlookClientID = OAuthAppConfig.outlookClientID
  @State private var outlookTenantID = OAuthAppConfig.outlookTenantID
  @State private var brokerBaseURL = OAuthAppConfig.brokerBaseURL

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("API Setup").font(.title2.bold())
        Spacer()
        Picker("API Setup", selection: $page) {
          Text("Credentials").tag(Page.credentials)
          Text("Documentation").tag(Page.documentation)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .fixedSize()
      }
      .padding(20)
      Divider()

      Form {
        switch page {
        case .credentials:
          Section("X") {
            TextField("OAuth 2.0 client ID", text: $xClientID)
            LabeledContent("Callback URI", value: OAuthAppConfig.callbackURI)
              .textSelection(.enabled)
          }
          Section("YouTube") {
            TextField("Google client ID", text: $youtubeClientID)
            SecureField("Desktop client secret (optional)", text: $youtubeClientSecret)
          }
          Section("Gmail") {
            TextField("Google client ID", text: $gmailClientID)
            SecureField("Desktop client secret (optional)", text: $gmailClientSecret)
          }
          Section("Outlook") {
            TextField("Microsoft client ID", text: $outlookClientID)
            TextField("Tenant ID (optional)", text: $outlookTenantID, prompt: Text("common"))
            LabeledContent("Callback URI", value: OAuthAppConfig.callbackURI)
              .textSelection(.enabled)
          }
          Section("Threads, Instagram, Facebook, LinkedIn and TikTok") {
            TextField("OAuth broker URL", text: $brokerBaseURL)
          }
        case .documentation:
          Section("Desktop apps") {
            documentation(for: .x, detail: "Register a native public client with the callback URI \(OAuthAppConfig.callbackURI).")
            documentation(for: .youtube, detail: "Create a Google desktop client. Enable YouTube Data API v3 and YouTube Analytics API.")
            documentation(for: .gmail, detail: "Create a Google desktop client (or reuse your YouTube client) and enable the Gmail API.")
            documentation(for: .outlook, detail: "Register a Microsoft Entra mobile/desktop public client with callback URI \(OAuthAppConfig.callbackURI) and delegated Mail.Send permission.")
          }
          Section {
            VStack(spacing: 8) {
              ForEach(PublishingPlatform.connectedPlatforms.filter { !$0.isEmail && $0 != .x && $0 != .youtube }) { platform in
                documentation(for: platform)
              }
            }
          } header: {
            Text("OAuth broker")
          } footer: {
            Text("These platforms use a shared broker. The default is http://localhost:3000 in Debug and https://finetext.app in Release.")
          }
        }
      }
      .formStyle(.grouped)

      Divider()
      HStack {
        if page == .credentials {
          Label("Saved in macOS Keychain", systemImage: "lock")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button(page == .credentials ? "Cancel" : "Close") { dismiss() }.keyboardShortcut(.cancelAction)
        if page == .credentials {
          Button("Save Credentials") {
            OAuthAppConfig.xClientID = xClientID
            OAuthAppConfig.youtubeClientID = youtubeClientID
            OAuthAppConfig.youtubeClientSecret = youtubeClientSecret
            OAuthAppConfig.gmailClientID = gmailClientID
            OAuthAppConfig.gmailClientSecret = gmailClientSecret
            OAuthAppConfig.outlookClientID = outlookClientID
            OAuthAppConfig.outlookTenantID = outlookTenantID
            OAuthAppConfig.brokerBaseURL = brokerBaseURL
            dismiss()
            studio.showOverlay("Saved OAuth credentials to macOS Keychain", symbol: "key.fill")
          }
          .keyboardShortcut(.defaultAction)
        }
      }
      .padding(16)
    }
    .frame(width: 600, height: 650)
  }

  private func documentation(for platform: PublishingPlatform, detail: String? = nil) -> some View {
    let capabilities = studio.publishingService.registry.connector(for: platform)?.capabilities
    return HStack(spacing: 12) {
      if detail != nil {
        PlatformIcon(platform: platform)
      } else {
        Image(systemName: platform.symbolName)
          .foregroundStyle(.secondary)
          .frame(width: 24, height: 23)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(platform.displayName).fontWeight(.medium)
        if let detail {
          Text(detail).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
      }
      Spacer()
      if let capabilities, let url = URL(string: capabilities.officialDocsURL) {
        Link(destination: url) {
          Label("API Docs", systemImage: "arrow.up.right")
        }
        .fixedSize()
        .accessibilityLabel("\(platform.displayName) API documentation")
      }
    }
  }
}
