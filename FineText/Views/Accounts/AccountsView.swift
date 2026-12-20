import SwiftUI

/// Section 5 Accounts & Permissions screen showing independent Publishing and Analytics states
/// across all seven platforms, OAuth PKCE connection sheet, and metered API refresh budget controls.
struct AccountsView: View {
  @Environment(StudioController.self) private var studio
  @State private var showConnectSheet = false
  @State private var pendingDisconnect: PublishingAccount?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Accounts & Permissions")
            .font(.headline)
          Text("Publishing and analytics permissions are managed independently. Tokens are stored in macOS Keychain.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          showConnectSheet = true
        } label: {
          Label("Connect Account", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 12)
      .background(.bar)

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          // Accounts Table
          VStack(spacing: 0) {
            HStack {
              Text("Platform").frame(width: 110, alignment: .leading)
              Text("Account").frame(width: 150, alignment: .leading)
              Text("Publishing").frame(width: 130, alignment: .leading)
              Text("Analytics").frame(width: 120, alignment: .leading)
              Text("Refresh").frame(width: 110, alignment: .leading)
              Spacer()
              Text("Actions").frame(width: 140, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.background.secondary)

            Divider()

            ForEach(studio.accounts) { account in
              accountRow(account)
              Divider()
            }
          }
          .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
          .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))

          // Metered API Refresh Budget Controls (Section 5 mockup)
          meteredBudgetCard

          // Official connector availability & documentation status
          connectorCapabilitiesCard
        }
        .padding(24)
      }
    }
    .sheet(isPresented: $showConnectSheet) {
      ConnectAccountSheet { newAccount, accessToken in
        studio.context.insert(newAccount)
        OAuthPKCEHelper.storeTokens(for: newAccount, accessToken: accessToken)
        try? studio.context.save()
        studio.reloadAll()
        studio.showOverlay("Connected \(newAccount.platform.displayName) (\(newAccount.handle))", symbol: "checkmark.circle")
      }
    }
    .confirmationDialog(
      "Disconnect \(pendingDisconnect?.handle ?? "")?",
      isPresented: Binding(
        get: { pendingDisconnect != nil },
        set: { if !$0 { pendingDisconnect = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Disconnect", role: .destructive) {
        if let acct = pendingDisconnect {
          OAuthPKCEHelper.clearTokens(for: acct)
          studio.context.delete(acct)
          try? studio.context.save()
          studio.reloadAll()
          studio.showOverlay("Disconnected \(acct.platform.displayName) & cleared Keychain tokens", symbol: "key.slash")
        }
        pendingDisconnect = nil
      }
    } message: {
      Text("Local drafts and permitted historical metrics remain stored on this Mac. OAuth tokens will be removed from macOS Keychain.")
    }
  }

  private func accountRow(_ account: PublishingAccount) -> some View {
    HStack {
      Label(account.platform.displayName, systemImage: account.platform.symbolName)
        .font(.callout.weight(.semibold))
        .frame(width: 110, alignment: .leading)

      VStack(alignment: .leading, spacing: 1) {
        Text(account.handle).font(.callout)
        Text(account.accountKind).font(.caption2).foregroundStyle(.secondary)
      }
      .frame(width: 150, alignment: .leading)

      Label(
        account.publishingPermission.displayName,
        systemImage: account.publishingPermission.canDirectPublish ? "checkmark.circle.fill" : "clock.badge.exclamationmark"
      )
      .font(.caption)
      .foregroundStyle(account.publishingPermission.canDirectPublish ? .green : .orange)
      .frame(width: 130, alignment: .leading)

      Label(
        account.analyticsPermission.displayName,
        systemImage: account.analyticsPermission.canCollectAnalytics ? "checkmark.circle.fill" : (account.analyticsPermission == .expired ? "exclamationmark.triangle.fill" : "minus.circle")
      )
      .font(.caption)
      .foregroundStyle(account.analyticsPermission.canCollectAnalytics ? .green : (account.analyticsPermission == .expired ? .orange : .secondary))
      .frame(width: 120, alignment: .leading)

      Picker("Refresh", selection: Binding(
        get: { account.refreshPolicy },
        set: { policy in
          account.refreshPolicy = policy
          account.autoRefreshEnabled = (policy == .auto || policy == .interval6h)
          try? studio.context.save()
          studio.reloadAll()
        }
      )) {
        ForEach(AnalyticsRefreshPolicy.allCases) { p in Text(p.displayName).tag(p) }
      }
      .labelsHidden()
      .frame(width: 105)

      Spacer()

      HStack(spacing: 6) {
        if account.publishingPermission == .expired || account.analyticsPermission == .expired {
          Button("Renew") {
            account.publishingPermission = .direct
            account.analyticsPermission = .active
            account.lastVerifiedAt = .now
            OAuthPKCEHelper.storeTokens(for: account, accessToken: "renewed_\(UUID().uuidString)")
            try? studio.context.save()
            studio.reloadAll()
            studio.showOverlay("Renewed \(account.platform.displayName) OAuth authorization", symbol: "checkmark.seal.fill")
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
        }
        Button(role: .destructive) {
          pendingDisconnect = account
        } label: {
          Image(systemName: "trash")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
      }
      .frame(width: 140, alignment: .trailing)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  private var meteredBudgetCard: some View {
    let meteredAccounts = studio.accounts.filter(\.isMetered)
    return VStack(alignment: .leading, spacing: 12) {
      Text("METERED API REFRESH")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)

      if let xAccount = meteredAccounts.first {
        Toggle("Limit automatic requests (\(xAccount.platform.displayName) · \(xAccount.handle))", isOn: Binding(
          get: { xAccount.autoRefreshEnabled },
          set: { enabled in
            xAccount.autoRefreshEnabled = enabled
            xAccount.refreshPolicy = enabled ? .interval6h : .manual
            try? studio.context.save()
            studio.reloadAll()
          }
        ))

        HStack(spacing: 14) {
          Picker("Monthly request limit", selection: Binding(
            get: { xAccount.monthlyRequestBudget },
            set: { val in
              xAccount.monthlyRequestBudget = val
              try? studio.context.save()
              studio.reloadAll()
            }
          )) {
            Text("100 requests / month").tag(100)
            Text("250 requests / month").tag(250)
            Text("500 requests / month").tag(500)
            Text("1,000 requests / month").tag(1000)
          }
          .frame(width: 240)

          Text("Used: \(xAccount.monthlyRequestsUsed) / \(xAccount.monthlyRequestBudget)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(xAccount.isBudgetExhausted ? .red : .secondary)

          Spacer()

          Toggle("Manual refresh only", isOn: Binding(
            get: { !xAccount.autoRefreshEnabled },
            set: { manualOnly in
              xAccount.autoRefreshEnabled = !manualOnly
              xAccount.refreshPolicy = manualOnly ? .manual : .interval6h
              try? studio.context.save()
              studio.reloadAll()
            }
          ))
        }
      } else {
        Text("Metered connectors (such as X) default to manual refresh until you enable automatic collection with a monthly request budget.")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
    }
    .padding(16)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
  }

  private var connectorCapabilitiesCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("PLATFORM CONNECTOR CAPABILITIES")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)

      ForEach(PublishingPlatform.allCases) { platform in
        let cap = studio.publishingService.registry.connector(for: platform).capabilities
        HStack(alignment: .top, spacing: 12) {
          Label(platform.displayName, systemImage: platform.symbolName)
            .font(.callout.weight(.medium))
            .frame(width: 110, alignment: .leading)
          Text(cap.availabilityNote)
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          if let docs = URL(string: cap.officialDocsURL) {
            Link("API Docs", destination: docs)
              .font(.caption)
          }
        }
      }
    }
    .padding(16)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
  }
}

/// Full-height macOS sheet for connecting a platform account via OAuth PKCE (stored in Keychain).
struct ConnectAccountSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var platform: PublishingPlatform = .x
  @State private var handle = ""
  @State private var displayName = ""
  @State private var accountKind = "Brand"
  @State private var grantPublishing = true
  @State private var grantAnalytics = true
  let onConnect: (PublishingAccount, String) -> Void

  var body: some View {
    let pkce = OAuthPKCEHelper.generatePKCE()

    return VStack(spacing: 0) {
      HStack {
        Text("Connect Publishing Account")
          .font(.headline)
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(18)

      Divider()

      Form {
        Picker("Platform", selection: $platform) {
          ForEach(PublishingPlatform.allCases) { p in
            Label(p.displayName, systemImage: p.symbolName).tag(p)
          }
        }
        TextField("Handle (e.g. @finetext)", text: $handle)
        TextField("Display Name", text: $displayName)
        TextField("Account Type (e.g. Professional, Managed Page)", text: $accountKind)
        Section("Requested Permissions") {
          Toggle("Direct Publishing", isOn: $grantPublishing)
          Toggle("Analytics & Insights", isOn: $grantAnalytics)
        }
        Section("OAuth PKCE Security") {
          Text("Challenge: \(pkce.challenge.prefix(22))… · Credentials stored in macOS Keychain.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .formStyle(.grouped)

      Divider()

      HStack {
        Spacer()
        Button("Authorize & Connect") {
          let resolvedHandle = handle.trimmed.isEmpty ? "@\(platform.rawValue)_account" : handle.trimmed
          let resolvedName = displayName.trimmed.isEmpty ? resolvedHandle : displayName.trimmed
          let pubPerm: AccountPublishingPermission = platform == .tiktok ? .exportOnly : (grantPublishing ? .direct : .missingPermission)
          let analyticsPerm: AccountAnalyticsPermission = grantAnalytics ? .active : .noAccess
          let account = PublishingAccount(
            platform: platform,
            handle: resolvedHandle,
            displayName: resolvedName,
            accountKind: accountKind.trimmed.isEmpty ? "Account" : accountKind.trimmed,
            publishingPermission: pubPerm,
            analyticsPermission: analyticsPerm
          )
          onConnect(account, "pkce_token_\(pkce.state)")
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(minWidth: 480, minHeight: 460)
  }
}
