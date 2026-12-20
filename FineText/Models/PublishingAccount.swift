import Foundation
import SwiftData

enum AccountPublishingPermission: String, CaseIterable, Codable, Sendable {
  case direct
  case missingPermission
  case exportOnly
  case auditPending
  case expired
  case disconnected

  var displayName: String {
    switch self {
    case .direct: "Direct"
    case .missingPermission: "Missing permission"
    case .exportOnly: "Export only"
    case .auditPending: "Audit pending"
    case .expired: "Expired"
    case .disconnected: "Disconnected"
    }
  }

  var canDirectPublish: Bool {
    self == .direct
  }
}

enum AccountAnalyticsPermission: String, CaseIterable, Codable, Sendable {
  case active
  case expired
  case noAccess
  case pending
  case revoked

  var displayName: String {
    switch self {
    case .active: "Active"
    case .expired: "Expired"
    case .noAccess: "No access"
    case .pending: "Pending"
    case .revoked: "Revoked"
    }
  }

  var canCollectAnalytics: Bool {
    self == .active
  }
}

enum AnalyticsRefreshPolicy: String, CaseIterable, Codable, Identifiable, Sendable {
  case auto
  case interval6h
  case manual
  case off

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .auto: "Auto"
    case .interval6h: "6 hours"
    case .manual: "Manual"
    case .off: "Off"
    }
  }
}

/// Connected social account storing publishing and analytics permissions independently.
/// OAuth tokens live in macOS Keychain; only opaque metadata is persisted in SwiftData.
@Model final class PublishingAccount {
  var id = UUID()
  var platformRaw = PublishingPlatform.x.rawValue
  var handle = ""
  var displayName = ""
  // Local label only. Provider identity and credentials survive alias edits.
  var alias: String?
  var accountKind = "Personal"
  var remoteAccountID = ""
  var grantedScopesRaw = ""
  var publishingPermissionRaw = AccountPublishingPermission.direct.rawValue
  var analyticsPermissionRaw = AccountAnalyticsPermission.active.rawValue
  var refreshPolicyRaw = AnalyticsRefreshPolicy.auto.rawValue
  var isMetered = false
  var autoRefreshEnabled = true
  var monthlyRequestBudget = 500
  var monthlyRequestsUsed = 0
  var isSimulated = false
  var tokenExpiresAt: Date?
  var connectedAt = Date.now
  var lastVerifiedAt: Date?

  init(
    platform: PublishingPlatform,
    handle: String,
    displayName: String,
    alias: String? = nil,
    accountKind: String = "Account",
    remoteAccountID: String = "",
    grantedScopes: [String] = [],
    publishingPermission: AccountPublishingPermission = .direct,
    analyticsPermission: AccountAnalyticsPermission = .active,
    refreshPolicy: AnalyticsRefreshPolicy? = nil,
    tokenExpiresAt: Date? = nil,
    isSimulated: Bool = false
  ) {
    self.platformRaw = platform.rawValue
    self.handle = handle
    self.displayName = displayName
    self.alias = alias?.trimmed
    self.accountKind = accountKind
    self.remoteAccountID = remoteAccountID
    self.grantedScopesRaw = grantedScopes.joined(separator: " ")
    self.publishingPermissionRaw = publishingPermission.rawValue
    let resolvedAnalyticsPermission: AccountAnalyticsPermission = platform.isEmail ? .noAccess : analyticsPermission
    self.analyticsPermissionRaw = resolvedAnalyticsPermission.rawValue
    self.tokenExpiresAt = tokenExpiresAt
    self.isMetered = platform.isMeteredAPI
    // Metered connectors default to manual refresh until the user enables automatic collection with a budget.
    if platform.isEmail {
      self.refreshPolicyRaw = AnalyticsRefreshPolicy.off.rawValue
      self.autoRefreshEnabled = false
    } else if let refreshPolicy {
      self.refreshPolicyRaw = refreshPolicy.rawValue
      self.autoRefreshEnabled = (refreshPolicy == .auto || refreshPolicy == .interval6h)
    } else if platform.isMeteredAPI {
      self.refreshPolicyRaw = AnalyticsRefreshPolicy.manual.rawValue
      self.autoRefreshEnabled = false
    } else {
      self.refreshPolicyRaw = resolvedAnalyticsPermission.canCollectAnalytics
        ? AnalyticsRefreshPolicy.auto.rawValue
        : AnalyticsRefreshPolicy.off.rawValue
      self.autoRefreshEnabled = resolvedAnalyticsPermission.canCollectAnalytics
    }
    self.isSimulated = isSimulated
  }

  var platform: PublishingPlatform {
    get { PublishingPlatform(rawValue: platformRaw) ?? .x }
    set { platformRaw = newValue.rawValue; isMetered = newValue.isMeteredAPI }
  }

  var publishingPermission: AccountPublishingPermission {
    get { AccountPublishingPermission(rawValue: publishingPermissionRaw) ?? .disconnected }
    set { publishingPermissionRaw = newValue.rawValue }
  }

  var analyticsPermission: AccountAnalyticsPermission {
    get { AccountAnalyticsPermission(rawValue: analyticsPermissionRaw) ?? .noAccess }
    set { analyticsPermissionRaw = newValue.rawValue }
  }

  var refreshPolicy: AnalyticsRefreshPolicy {
    get { AnalyticsRefreshPolicy(rawValue: refreshPolicyRaw) ?? .manual }
    set { refreshPolicyRaw = newValue.rawValue }
  }

  var grantedScopes: [String] {
    get { grantedScopesRaw.split(separator: " ").map(String.init) }
    set { grantedScopesRaw = newValue.joined(separator: " ") }
  }

  var accountLabel: String {
    guard let alias, !alias.isEmpty else { return handle }
    return "\(alias) · \(handle)"
  }

  var keychainAccessTokenKey: String { "oauth.access.\(platformRaw).\(id.uuidString)" }
  var keychainRefreshTokenKey: String { "oauth.refresh.\(platformRaw).\(id.uuidString)" }

  var isBudgetExhausted: Bool {
    isMetered && monthlyRequestBudget > 0 && monthlyRequestsUsed >= monthlyRequestBudget
  }

  var canAutoRefreshAnalytics: Bool {
    analyticsPermission.canCollectAnalytics
      && autoRefreshEnabled
      && refreshPolicy != .off
      && refreshPolicy != .manual
      && !isBudgetExhausted
  }
}

extension Array where Element == PublishingAccount {
  /// Only unassigned destinations may default to the sole connected account.
  func publishingAccount(for platform: PublishingPlatform, id: UUID?) -> PublishingAccount? {
    if let id { return first { $0.id == id && $0.platform == platform } }
    let matches = filter { $0.platform == platform }
    return matches.count == 1 ? matches.first : nil
  }

  /// Resolves an email account by explicit ID, or defaults only when a single email account is connected.
  func emailAccount(id: UUID?) -> PublishingAccount? {
    let matches = filter { $0.platform.isEmail }
    if let id { return matches.first { $0.id == id } }
    return matches.count == 1 ? matches.first : nil
  }
}
