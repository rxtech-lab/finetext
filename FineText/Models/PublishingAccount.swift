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
  var accountKind = "Personal"
  var publishingPermissionRaw = AccountPublishingPermission.direct.rawValue
  var analyticsPermissionRaw = AccountAnalyticsPermission.active.rawValue
  var refreshPolicyRaw = AnalyticsRefreshPolicy.auto.rawValue
  var isMetered = false
  var autoRefreshEnabled = true
  var monthlyRequestBudget = 500
  var monthlyRequestsUsed = 0
  var isSimulated = true
  var tokenExpiresAt: Date?
  var connectedAt = Date.now
  var lastVerifiedAt: Date?

  init(
    platform: PublishingPlatform,
    handle: String,
    displayName: String,
    accountKind: String = "Account",
    publishingPermission: AccountPublishingPermission = .direct,
    analyticsPermission: AccountAnalyticsPermission = .active,
    refreshPolicy: AnalyticsRefreshPolicy? = nil,
    isSimulated: Bool = true
  ) {
    self.platformRaw = platform.rawValue
    self.handle = handle
    self.displayName = displayName
    self.accountKind = accountKind
    self.publishingPermissionRaw = publishingPermission.rawValue
    self.analyticsPermissionRaw = analyticsPermission.rawValue
    self.isMetered = platform.isMeteredAPI
    // Metered connectors default to manual refresh until the user enables automatic collection with a budget.
    if let refreshPolicy {
      self.refreshPolicyRaw = refreshPolicy.rawValue
      self.autoRefreshEnabled = (refreshPolicy == .auto || refreshPolicy == .interval6h)
    } else if platform.isMeteredAPI {
      self.refreshPolicyRaw = AnalyticsRefreshPolicy.manual.rawValue
      self.autoRefreshEnabled = false
    } else {
      self.refreshPolicyRaw = analyticsPermission.canCollectAnalytics
        ? AnalyticsRefreshPolicy.auto.rawValue
        : AnalyticsRefreshPolicy.off.rawValue
      self.autoRefreshEnabled = analyticsPermission.canCollectAnalytics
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
