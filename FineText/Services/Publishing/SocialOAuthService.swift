#if os(macOS)
import AppKit
#else
import UIKit
#endif
import AuthenticationServices
import Foundation

/// Result returned by a completed live OAuth authorization flow.
struct OAuthAuthorizationResult: Decodable, Sendable {
  let platform: PublishingPlatform
  let remoteAccountID: String
  let handle: String
  let displayName: String
  let accountKind: String
  let grantedScopes: [String]
  let publishingPermission: AccountPublishingPermission
  let analyticsPermission: AccountAnalyticsPermission

  @MainActor
  func validateIdentity(in accounts: [PublishingAccount], renewing existing: PublishingAccount? = nil) throws {
    guard !remoteAccountID.trimmed.isEmpty else {
      throw SocialOAuthError.providerError("Couldn’t identify the signed-in account.")
    }
    if let existing, existing.platform != platform || existing.remoteAccountID != remoteAccountID {
      throw SocialOAuthError.providerError("Sign in as \(existing.handle) to renew access, or connect a different account separately.")
    }
    if let duplicate = accounts.first(where: {
      !$0.isSimulated && $0.platform == platform && $0.remoteAccountID == remoteAccountID && $0.id != existing?.id
    }) {
      throw SocialOAuthError.providerError("\(duplicate.accountLabel) is already connected. Sign in with a different account.")
    }
  }
}

enum SocialOAuthError: LocalizedError, Sendable {
  case userCancelled
  case providerError(String)

  var errorDescription: String? {
    switch self {
    case .userCancelled: "Authorization was cancelled."
    case .providerError(let message): message
    }
  }
}

@MainActor
private final class OAuthPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
  #if os(iOS)
  let anchor: ASPresentationAnchor

  init(anchor: ASPresentationAnchor) {
    self.anchor = anchor
  }
  #endif

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    #if os(macOS)
    NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    #else
    anchor
    #endif
  }
}

enum SocialOAuthService {
  struct Start: Decodable, Sendable {
    let state: String
    let url: URL
  }

  static func ticket(from callback: URL, platform: PublishingPlatform, state: String) throws -> String {
    let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func value(_ name: String) -> String? {
      let matches = items.filter { $0.name == name }
      return matches.count == 1 ? matches.first?.value : nil
    }
    guard callback.scheme == "finetext", callback.host == "account-connected",
          value("platform") == platform.rawValue, value("state") == state else {
      throw SocialOAuthError.providerError("Sign-in did not match this request. Try again.")
    }
    if value("error") == "cancelled" { throw SocialOAuthError.userCancelled }
    guard !items.contains(where: { $0.name == "error" }),
          let ticket = value("ticket"), UUID(uuidString: ticket) != nil else {
      throw SocialOAuthError.providerError("Sign-in failed. Try connecting again.")
    }
    return ticket
  }

  @MainActor
  static func authorize(platform: PublishingPlatform, accounts: [PublishingAccount],
                        renewing: PublishingAccount? = nil, grantPublishing: Bool = true,
                        grantAnalytics: Bool = true) async throws -> OAuthAuthorizationResult {
    guard platform != .custom else { throw SocialOAuthError.providerError("Custom platforms use manual posting.") }
    if platform == .flowcyBlog {
      #if canImport(RxAuthSwift)
      let flowcy = FlowcyAccount.shared
      guard flowcy.isSignedIn, let user = flowcy.user else { throw FlowcyError.signedOut }
      // The admin endpoint verifies the live role, including on renewal.
      _ = try await flowcy.blogPage(offset: 0)
      guard flowcy.user?.id == user.id else { throw FlowcyError.signedOut }
      let result = OAuthAuthorizationResult(platform: platform, remoteAccountID: user.id,
        handle: user.email ?? user.name ?? user.id, displayName: user.name ?? "Flowcy Blog",
        accountKind: "RxLab admin", grantedScopes: ["blog"],
        publishingPermission: grantPublishing ? .direct : .missingPermission,
        analyticsPermission: grantAnalytics ? .active : .noAccess)
      try result.validateIdentity(in: accounts, renewing: renewing)
      return result
      #else
      throw SocialOAuthError.providerError("Sign in with RxLab in FineText.")
      #endif
    }
    let start: Start = try await PostServer.request([
      "action": "beginOAuth", "platform": platform.rawValue, "grantPublishing": grantPublishing,
      "grantAnalytics": !platform.isEmail && grantAnalytics
    ])
    guard start.url.scheme == "https", UUID(uuidString: start.state) != nil else {
      throw SocialOAuthError.providerError("Invalid sign-in link.")
    }
    let callback = try await runWebAuthSession(url: start.url, callbackScheme: "finetext")
    let ticket = try ticket(from: callback, platform: platform, state: start.state)
    let existing = accounts.filter { !$0.isSimulated && $0.platform == platform && !$0.remoteAccountID.isEmpty }
    var body: [String: Any] = ["action": "finishOAuth", "state": start.state, "ticket": ticket,
                               "platform": platform.rawValue, "existing": existing.map(\.remoteAccountID)]
    body["renewing"] = renewing?.remoteAccountID
    let result: OAuthAuthorizationResult = try await PostServer.request(body)
    guard result.platform == platform else { throw SocialOAuthError.providerError("Incorrect provider.") }
    try result.validateIdentity(in: accounts, renewing: renewing)
    return result
  }

  @MainActor
  static func renew(_ account: PublishingAccount, in accounts: [PublishingAccount]) async throws {
    let result = try await authorize(platform: account.platform, accounts: accounts, renewing: account,
                                     grantPublishing: true,
                                     grantAnalytics: account.analyticsPermission != .noAccess)
    account.handle = result.handle
    account.displayName = result.displayName
    account.accountKind = result.accountKind
    account.grantedScopes = result.grantedScopes
    account.publishingPermission = result.publishingPermission
    account.analyticsPermission = result.analyticsPermission
    account.tokenExpiresAt = nil
    account.lastVerifiedAt = .now
    clearLegacyTokens(account)
  }

  @MainActor
  static func disconnect(_ account: PublishingAccount) async throws {
    guard !account.isSimulated, account.platform != .flowcyBlog else { return }
    struct Receipt: Decodable { let disconnected: Bool }
    let _: Receipt = try await PostServer.request(["action": "disconnect", "platform": account.platform.rawValue,
                                                   "accountID": account.remoteAccountID])
    clearLegacyTokens(account)
  }

  @MainActor
  private static func clearLegacyTokens(_ account: PublishingAccount) {
    Keychain.delete(account: account.keychainAccessTokenKey)
    Keychain.delete(account: account.keychainRefreshTokenKey)
  }

  @MainActor
  private static func runWebAuthSession(url: URL, callbackScheme: String) async throws -> URL {
    #if os(iOS)
    guard let anchor = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive })?.keyWindow else {
      throw SocialOAuthError.providerError("Open FineText to connect an account.")
    }
    let provider = OAuthPresentationContextProvider(anchor: anchor)
    #else
    let provider = OAuthPresentationContextProvider()
    #endif
    defer { withExtendedLifetime(provider) {} }
    return try await withCheckedThrowingContinuation { continuation in
      // AuthenticationServices may complete off the main actor. Only resume the continuation here.
      let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { @Sendable callbackURL, error in
        if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
          continuation.resume(throwing: SocialOAuthError.userCancelled)
          return
        }
        if let error {
          continuation.resume(throwing: SocialOAuthError.providerError(error.localizedDescription))
          return
        }
        guard let callbackURL else {
          continuation.resume(throwing: SocialOAuthError.providerError("Missing sign-in callback."))
          return
        }
        continuation.resume(returning: callbackURL)
      }
      session.presentationContextProvider = provider
      session.prefersEphemeralWebBrowserSession = true
      if !session.start() {
        continuation.resume(throwing: SocialOAuthError.providerError("Could not start ASWebAuthenticationSession."))
      }
    }
  }
}
