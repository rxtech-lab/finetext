#if os(macOS)
import AppKit
#else
import UIKit
#endif
import AuthenticationServices
import Foundation
import Network

/// Result returned by a completed live OAuth authorization flow.
struct OAuthAuthorizationResult: Sendable {
  let platform: PublishingPlatform
  let remoteAccountID: String
  let handle: String
  let displayName: String
  let accountKind: String
  let accessToken: String
  let refreshToken: String?
  let expiresAt: Date?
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
  case missingClientID(PublishingPlatform)
  case invalidConfiguration(String)
  case userCancelled
  case stateMismatch
  case missingAuthorizationCode
  case providerError(String)
  case tokenExchangeFailed(String)
  case tokenRefreshFailed(String)
  case missingAccessToken
  case loopbackFailed(String)

  var errorDescription: String? {
    switch self {
    case .missingClientID(let platform):
      return "Open API Setup in Accounts and add your \(platform.displayName) client ID under Credentials."
    case .invalidConfiguration(let detail):
      return "Invalid OAuth configuration: \(detail)"
    case .userCancelled:
      return "Authorization was cancelled."
    case .stateMismatch:
      return "OAuth state mismatch. Please try connecting again."
    case .missingAuthorizationCode:
      return "The authorization callback did not include an authorization code."
    case .providerError(let msg):
      return "Platform authorization error: \(msg)"
    case .tokenExchangeFailed(let msg):
      return "Token exchange failed: \(msg)"
    case .tokenRefreshFailed(let msg):
      return "Token refresh failed: \(msg)"
    case .missingAccessToken:
      return "No OAuth access token found in Keychain. Reconnect the account."
    case .loopbackFailed(let msg):
      return "Local OAuth callback listener failed: \(msg)"
    }
  }
}

/// Reads OAuth client configuration from Keychain overrides first, falling back to Info.plist (xcconfig).
enum OAuthAppConfig {
  static let callbackScheme = "finetext"
  static let callbackURI = "finetext://oauth-callback"

  private static let xClientIDKey = "oauth.app.x.client_id"
  private static let youtubeClientIDKey = "oauth.app.youtube.client_id"
  private static let youtubeClientSecretKey = "oauth.app.youtube.client_secret"
  private static let gmailClientIDKey = "oauth.app.gmail.client_id"
  private static let gmailClientSecretKey = "oauth.app.gmail.client_secret"
  private static let outlookClientIDKey = "oauth.app.outlook.client_id"
  private static let outlookTenantIDKey = "oauth.app.outlook.tenant_id"
  private static let brokerURLKey = "oauth.app.broker_base_url"

  static var xClientID: String {
    get { nonEmpty(Keychain.get(account: xClientIDKey)) ?? "" }
    set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), account: xClientIDKey) }
  }

  static var youtubeClientID: String {
    get { nonEmpty(Keychain.get(account: youtubeClientIDKey)) ?? "" }
    set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), account: youtubeClientIDKey) }
  }

  static var youtubeClientSecret: String {
    get { nonEmpty(Keychain.get(account: youtubeClientSecretKey)) ?? "" }
    set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), account: youtubeClientSecretKey) }
  }

  static var gmailClientID: String {
    get { nonEmpty(Keychain.get(account: gmailClientIDKey)) ?? "" }
    set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), account: gmailClientIDKey) }
  }

  static var gmailClientSecret: String {
    get { nonEmpty(Keychain.get(account: gmailClientSecretKey)) ?? "" }
    set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), account: gmailClientSecretKey) }
  }

  static var outlookClientID: String {
    get { nonEmpty(Keychain.get(account: outlookClientIDKey)) ?? "" }
    set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), account: outlookClientIDKey) }
  }

  static var outlookTenantID: String {
    get { nonEmpty(Keychain.get(account: outlookTenantIDKey)) ?? "" }
    set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), account: outlookTenantIDKey) }
  }

  static func validatedOutlookTenantID(_ raw: String? = nil) throws -> String {
    let candidate = (raw ?? outlookTenantID).trimmingCharacters(in: .whitespacesAndNewlines)
    if candidate.isEmpty { return "common" }
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
    guard candidate.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
      throw SocialOAuthError.invalidConfiguration("Outlook tenant ID must be a tenant GUID, domain, or 'common'.")
    }
    return candidate
  }

  static var brokerBaseURL: String {
    get {
      let raw = nonEmpty(Keychain.get(account: brokerURLKey)) ?? infoString("OAuthBrokerBaseURL") ?? defaultBrokerURL
      return raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    }
    set {
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      Keychain.set(trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed, account: brokerURLKey)
    }
  }

  private static var defaultBrokerURL: String {
    #if DEBUG
    return "http://localhost:3000"
    #else
    return "https://finetext.app"
    #endif
  }

  private static func nonEmpty(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func infoString(_ key: String) -> String? {
    guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

#if os(macOS)
/// Ephemeral localhost HTTP listener (`http://127.0.0.1:<port>/callback`) for Google Desktop OAuth PKCE.
@MainActor
final class LoopbackOAuthServer {
  private var listener: NWListener?
  private var callbacks: AsyncThrowingStream<URL, Error>?
  private let queue = DispatchQueue(label: "app.rxlab.finetext.oauth.loopback")

  func start() async throws -> URL {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
    let listener = try NWListener(using: params)
    self.listener = listener

    let (ready, startup) = AsyncThrowingStream<URL, Error>.makeStream()
    let (callbacks, callback) = AsyncThrowingStream<URL, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
    self.callbacks = callbacks

    // Network requires a handler before start. Buffer the redirect even if the
    // browser returns before waitForCallback() starts consuming it.
    listener.newConnectionHandler = { @Sendable [weak listener, queue] connection in
      guard let port = listener?.port?.rawValue else {
        connection.cancel()
        return
      }
      connection.start(queue: queue)
      Self.receive(connection, port: port, callback: callback)
    }
    listener.stateUpdateHandler = { @Sendable [weak listener] state in
      switch state {
      case .ready:
        guard let port = listener?.port?.rawValue, port > 0,
              let url = URL(string: "http://127.0.0.1:\(port)/callback") else {
          startup.finish(throwing: SocialOAuthError.loopbackFailed("No callback port was assigned."))
          return
        }
        startup.yield(url)
        startup.finish()
      case .failed(let error):
        let failure = SocialOAuthError.loopbackFailed(error.localizedDescription)
        startup.finish(throwing: failure)
        callback.finish(throwing: failure)
      case .cancelled:
        startup.finish()
        callback.finish()
      default:
        break
      }
    }
    listener.start(queue: queue)

    do {
      var iterator = ready.makeAsyncIterator()
      guard let url = try await iterator.next() else { throw SocialOAuthError.userCancelled }
      return url
    } catch {
      stop()
      throw error
    }
  }

  func waitForCallback(timeoutSeconds: TimeInterval = 180) async throws -> URL {
    guard let listener, let callbacks else {
      throw SocialOAuthError.loopbackFailed("Loopback server was not started.")
    }
    let timeout = Task {
      try await Task.sleep(for: .seconds(timeoutSeconds))
      listener.cancel()
    }
    defer {
      timeout.cancel()
      stop()
    }
    var iterator = callbacks.makeAsyncIterator()
    guard let url = try await iterator.next() else { throw SocialOAuthError.userCancelled }
    return url
  }

  private nonisolated static func receive(
    _ connection: NWConnection, port: UInt16, callback: AsyncThrowingStream<URL, Error>.Continuation
  ) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
      guard let data, let request = String(data: data, encoding: .utf8),
            let firstLine = request.split(separator: "\r\n").first else {
        connection.cancel()
        return
      }
      let parts = firstLine.split(separator: " ")
      guard parts.count >= 3, parts[0] == "GET",
            parts[1] == "/callback" || parts[1].hasPrefix("/callback?"),
            let url = URL(string: "http://127.0.0.1:\(port)\(parts[1])") else {
        let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(notFound.utf8), completion: .contentProcessed { _ in connection.cancel() })
        return
      }
      let html = """
      <!doctype html><html><head><meta charset="utf-8"><title>FineText</title>
      <style>body{font-family:-apple-system,sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;background:#111;color:#f5f5f7;}
      .card{text-align:center;padding:32px;border-radius:14px;background:#1c1c1e;max-width:420px;}</style></head>
      <body><div class="card"><h2>Connected to FineText</h2><p>Authorization complete. You can close this browser tab and return to FineText.</p></div></body></html>
      """
      let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
      connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
        connection.cancel()
        callback.yield(url)
        callback.finish()
      })
    }
  }

  func stop() {
    listener?.cancel()
    listener = nil
    callbacks = nil
  }
}

#endif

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

/// Handles live OAuth 2.0 PKCE authorization, token exchange, profile discovery, and token refresh
/// for all platforms (direct desktop PKCE for X, YouTube, Gmail & Outlook; stateless broker for Meta, LinkedIn, TikTok).
enum SocialOAuthService {
  // MARK: - Interactive Authorization

  @MainActor
  static func authorize(
    platform: PublishingPlatform,
    grantPublishing: Bool = true,
    grantAnalytics: Bool = true
  ) async throws -> OAuthAuthorizationResult {
    switch platform {
    case .x:
      return try await authorizeX(grantPublishing: grantPublishing, grantAnalytics: grantAnalytics)
    #if os(macOS)
    case .youtube:
      return try await authorizeYouTube(grantPublishing: grantPublishing, grantAnalytics: grantAnalytics)
    case .gmail:
      return try await authorizeGmail(grantSending: grantPublishing)
    #else
    case .youtube, .gmail:
      throw SocialOAuthError.invalidConfiguration("Google desktop sign-in requires FineText on Mac.")
    #endif
    case .outlook:
      return try await authorizeOutlook(grantSending: grantPublishing)
    case .custom:
      throw SocialOAuthError.invalidConfiguration("Custom platforms use manual posting.")
    case .threads, .instagram, .facebook, .linkedin, .tiktok:
      return try await authorizeViaBroker(
        platform: platform,
        grantPublishing: grantPublishing,
        grantAnalytics: grantAnalytics
      )
    }
  }

  // MARK: - X (Direct Desktop PKCE, zero backend)

  @MainActor
  private static func authorizeX(grantPublishing: Bool, grantAnalytics: Bool) async throws -> OAuthAuthorizationResult {
    let clientID = OAuthAppConfig.xClientID
    guard !clientID.isEmpty else { throw SocialOAuthError.missingClientID(.x) }

    let pkce = OAuthPKCEHelper.generatePKCE()
    var scopes = ["users.read", "tweet.read", "offline.access"]
    if grantPublishing {
      scopes.append("tweet.write")
      scopes.append("media.write")
    }

    var comps = URLComponents(string: "https://x.com/i/oauth2/authorize")!
    comps.queryItems = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: clientID),
      URLQueryItem(name: "redirect_uri", value: OAuthAppConfig.callbackURI),
      URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
      URLQueryItem(name: "state", value: pkce.state),
      URLQueryItem(name: "code_challenge", value: pkce.challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
    ]
    guard let authURL = comps.url else {
      throw SocialOAuthError.invalidConfiguration("Could not build X authorize URL.")
    }

    let callbackURL = try await runWebAuthSession(url: authURL, callbackScheme: OAuthAppConfig.callbackScheme)
    let code = try extractCode(from: callbackURL, expectedState: pkce.state)

    // Exchange authorization code for tokens directly with X API v2
    let token = try await postFormToken(
      url: URL(string: "https://api.x.com/2/oauth2/token")!,
      params: [
        "code": code,
        "grant_type": "authorization_code",
        "client_id": clientID,
        "redirect_uri": OAuthAppConfig.callbackURI,
        "code_verifier": pkce.verifier,
      ]
    )

    // Discover authenticated X user profile
    var meReq = URLRequest(url: URL(string: "https://api.x.com/2/users/me?user.fields=username,name")!)
    meReq.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
    let (meData, meResp) = try await URLSession.shared.data(for: meReq)
    try ensureHTTP2xx(meResp, data: meData, context: "X profile lookup")

    struct XUserResponse: Decodable {
      struct DataObj: Decodable { let id: String; let name: String; let username: String }
      let data: DataObj
    }
    let user = try JSONDecoder().decode(XUserResponse.self, from: meData).data
    let granted = token.scopeList.isEmpty ? scopes : token.scopeList
    let hasWrite = granted.contains("tweet.write")
    let hasRead = granted.contains("tweet.read")

    return OAuthAuthorizationResult(
      platform: .x,
      remoteAccountID: user.id,
      handle: "@\(user.username)",
      displayName: user.name,
      accountKind: "X Account",
      accessToken: token.accessToken,
      refreshToken: token.refreshToken,
      expiresAt: token.expiresAt,
      grantedScopes: granted,
      publishingPermission: hasWrite ? .direct : .missingPermission,
      analyticsPermission: (grantAnalytics && hasRead) ? .active : .noAccess
    )
  }

  #if os(macOS)
  // MARK: - YouTube (Direct Google Desktop PKCE with loopback redirect, zero backend)

  @MainActor
  private static func authorizeYouTube(grantPublishing: Bool, grantAnalytics: Bool) async throws -> OAuthAuthorizationResult {
    let clientID = OAuthAppConfig.youtubeClientID
    guard !clientID.isEmpty else { throw SocialOAuthError.missingClientID(.youtube) }

    let pkce = OAuthPKCEHelper.generatePKCE()
    var scopes = ["https://www.googleapis.com/auth/youtube.readonly"]
    if grantPublishing {
      scopes.append("https://www.googleapis.com/auth/youtube.upload")
    }
    if grantAnalytics {
      scopes.append("https://www.googleapis.com/auth/yt-analytics.readonly")
    }

    let loopback = LoopbackOAuthServer()
    let redirectURL = try await loopback.start()
    defer { loopback.stop() }

    var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    comps.queryItems = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: clientID),
      URLQueryItem(name: "redirect_uri", value: redirectURL.absoluteString),
      URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
      URLQueryItem(name: "access_type", value: "offline"),
      URLQueryItem(name: "prompt", value: "select_account consent"),
      URLQueryItem(name: "state", value: pkce.state),
      URLQueryItem(name: "code_challenge", value: pkce.challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
    ]
    guard let authURL = comps.url else {
      throw SocialOAuthError.invalidConfiguration("Could not build Google authorize URL.")
    }

    // Open system browser for Google Desktop loopback OAuth (recommended by RFC 8252 & Google)
    NSWorkspace.shared.open(authURL)
    let callbackURL = try await loopback.waitForCallback()
    NSApp.activate(ignoringOtherApps: true)

    let code = try extractCode(from: callbackURL, expectedState: pkce.state)

    var form: [String: String] = [
      "code": code,
      "client_id": clientID,
      "redirect_uri": redirectURL.absoluteString,
      "grant_type": "authorization_code",
      "code_verifier": pkce.verifier,
    ]
    let secret = OAuthAppConfig.youtubeClientSecret
    if !secret.isEmpty {
      form["client_secret"] = secret
    }

    let token = try await postFormToken(url: URL(string: "https://oauth2.googleapis.com/token")!, params: form)

    // Discover authenticated YouTube channel
    var chReq = URLRequest(url: URL(string: "https://www.googleapis.com/youtube/v3/channels?part=snippet&mine=true")!)
    chReq.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
    let (chData, chResp) = try await URLSession.shared.data(for: chReq)
    try ensureHTTP2xx(chResp, data: chData, context: "YouTube channel lookup")

    struct YTChannelResponse: Decodable {
      struct Item: Decodable {
        struct Snippet: Decodable {
          let title: String
          let customUrl: String?
        }
        let id: String
        let snippet: Snippet
      }
      let items: [Item]?
    }
    let channel = try JSONDecoder().decode(YTChannelResponse.self, from: chData).items?.first
    guard let channelID = channel?.id, !channelID.isEmpty else {
      throw SocialOAuthError.providerError("Sign in with an account that has a YouTube channel.")
    }
    let title = channel?.snippet.title ?? "YouTube Channel"
    let handle = channel?.snippet.customUrl ?? title

    let granted = token.scopeList.isEmpty ? scopes : token.scopeList
    let hasUpload = granted.contains(where: { $0.contains("youtube.upload") || $0.hasSuffix("/youtube") })
    let hasAnalytics = granted.contains(where: { $0.contains("yt-analytics.readonly") || $0.contains("youtube.readonly") })

    return OAuthAuthorizationResult(
      platform: .youtube,
      remoteAccountID: channelID,
      handle: handle,
      displayName: title,
      accountKind: "Channel",
      accessToken: token.accessToken,
      refreshToken: token.refreshToken,
      expiresAt: token.expiresAt,
      grantedScopes: granted,
      publishingPermission: hasUpload ? .direct : .missingPermission,
      analyticsPermission: (grantAnalytics && hasAnalytics) ? .active : .noAccess
    )
  }

  // MARK: - Gmail (Direct Google Desktop PKCE with loopback redirect, zero backend)

  static func gmailScopes(grantSending: Bool) -> [String] {
    var scopes = ["openid", "email", "profile"]
    if grantSending {
      scopes.append("https://www.googleapis.com/auth/gmail.send")
    }
    return scopes
  }

  static func gmailAuthorizeURL(
    clientID: String,
    redirectURI: String,
    pkce: OAuthPKCEHelper.PKCEPair,
    grantSending: Bool = true
  ) throws -> URL {
    let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedID.isEmpty else { throw SocialOAuthError.missingClientID(.gmail) }
    let scopes = gmailScopes(grantSending: grantSending)
    var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    comps.queryItems = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: trimmedID),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
      URLQueryItem(name: "access_type", value: "offline"),
      URLQueryItem(name: "prompt", value: "select_account consent"),
      URLQueryItem(name: "state", value: pkce.state),
      URLQueryItem(name: "code_challenge", value: pkce.challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
    ]
    guard let authURL = comps.url else {
      throw SocialOAuthError.invalidConfiguration("Could not build Gmail authorize URL.")
    }
    return authURL
  }

  @MainActor
  private static func authorizeGmail(grantSending: Bool) async throws -> OAuthAuthorizationResult {
    let clientID = OAuthAppConfig.gmailClientID
    guard !clientID.isEmpty else { throw SocialOAuthError.missingClientID(.gmail) }

    let pkce = OAuthPKCEHelper.generatePKCE()
    let scopes = gmailScopes(grantSending: grantSending)

    let loopback = LoopbackOAuthServer()
    let redirectURL = try await loopback.start()
    defer { loopback.stop() }

    let authURL = try gmailAuthorizeURL(
      clientID: clientID,
      redirectURI: redirectURL.absoluteString,
      pkce: pkce,
      grantSending: grantSending
    )

    NSWorkspace.shared.open(authURL)
    let callbackURL = try await loopback.waitForCallback()
    NSApp.activate(ignoringOtherApps: true)

    let code = try extractCode(from: callbackURL, expectedState: pkce.state)

    var form: [String: String] = [
      "code": code,
      "client_id": clientID,
      "redirect_uri": redirectURL.absoluteString,
      "grant_type": "authorization_code",
      "code_verifier": pkce.verifier,
    ]
    let secret = OAuthAppConfig.gmailClientSecret
    if !secret.isEmpty {
      form["client_secret"] = secret
    }

    let token = try await postFormToken(url: URL(string: "https://oauth2.googleapis.com/token")!, params: form)

    var userReq = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
    userReq.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
    let (userData, userResp) = try await URLSession.shared.data(for: userReq)
    try ensureHTTP2xx(userResp, data: userData, context: "Gmail profile lookup")

    struct GoogleUserInfo: Decodable {
      let sub: String?
      let email: String?
      let name: String?
    }
    let info = try JSONDecoder().decode(GoogleUserInfo.self, from: userData)
    let email = info.email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !email.isEmpty else {
      throw SocialOAuthError.providerError("Sign in with a Google account that includes an email address.")
    }
    let remoteID = {
      let sub = info.sub?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return sub.isEmpty ? email.lowercased() : sub
    }()
    let displayName = {
      let name = info.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return name.isEmpty ? email : name
    }()

    let granted = token.scopeList.isEmpty ? scopes : token.scopeList
    let hasSend = granted.contains {
      $0.contains("gmail.send") || $0.hasSuffix("/mail.google.com/") || $0 == "https://mail.google.com/"
    }

    return OAuthAuthorizationResult(
      platform: .gmail,
      remoteAccountID: remoteID,
      handle: email,
      displayName: displayName,
      accountKind: "Gmail",
      accessToken: token.accessToken,
      refreshToken: token.refreshToken,
      expiresAt: token.expiresAt,
      grantedScopes: granted,
      publishingPermission: hasSend ? .direct : .missingPermission,
      analyticsPermission: .noAccess
    )
  }

  #endif

  // MARK: - Outlook (Direct Microsoft Entra Desktop PKCE, zero backend — same callback flow as X)

  static func outlookScopes(grantSending: Bool) -> [String] {
    var scopes = ["openid", "profile", "email", "offline_access", "User.Read"]
    if grantSending {
      scopes.append("Mail.Send")
    }
    return scopes
  }

  static func outlookAuthorizeURL(
    clientID: String,
    tenantID: String = "",
    redirectURI: String = OAuthAppConfig.callbackURI,
    pkce: OAuthPKCEHelper.PKCEPair,
    grantSending: Bool = true
  ) throws -> URL {
    let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedID.isEmpty else { throw SocialOAuthError.missingClientID(.outlook) }
    let tenant = try OAuthAppConfig.validatedOutlookTenantID(tenantID)
    let scopes = outlookScopes(grantSending: grantSending)
    var comps = URLComponents(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/authorize")!
    comps.queryItems = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: trimmedID),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
      URLQueryItem(name: "state", value: pkce.state),
      URLQueryItem(name: "code_challenge", value: pkce.challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "prompt", value: "select_account"),
    ]
    guard let authURL = comps.url else {
      throw SocialOAuthError.invalidConfiguration("Could not build Outlook authorize URL.")
    }
    return authURL
  }

  @MainActor
  private static func authorizeOutlook(grantSending: Bool) async throws -> OAuthAuthorizationResult {
    let clientID = OAuthAppConfig.outlookClientID
    guard !clientID.isEmpty else { throw SocialOAuthError.missingClientID(.outlook) }
    let tenant = try OAuthAppConfig.validatedOutlookTenantID()

    let pkce = OAuthPKCEHelper.generatePKCE()
    let scopes = outlookScopes(grantSending: grantSending)
    let authURL = try outlookAuthorizeURL(
      clientID: clientID,
      tenantID: tenant,
      redirectURI: OAuthAppConfig.callbackURI,
      pkce: pkce,
      grantSending: grantSending
    )

    let callbackURL = try await runWebAuthSession(url: authURL, callbackScheme: OAuthAppConfig.callbackScheme)
    let code = try extractCode(from: callbackURL, expectedState: pkce.state)

    guard let tokenURL = URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token") else {
      throw SocialOAuthError.invalidConfiguration("Could not build Outlook token URL.")
    }
    let token = try await postFormToken(
      url: tokenURL,
      params: [
        "code": code,
        "grant_type": "authorization_code",
        "client_id": clientID,
        "redirect_uri": OAuthAppConfig.callbackURI,
        "code_verifier": pkce.verifier,
        "scope": scopes.joined(separator: " "),
      ]
    )

    var meReq = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me?$select=id,displayName,mail,userPrincipalName")!)
    meReq.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
    let (meData, meResp) = try await URLSession.shared.data(for: meReq)
    try ensureHTTP2xx(meResp, data: meData, context: "Outlook profile lookup")

    struct MicrosoftUser: Decodable {
      let id: String
      let displayName: String?
      let mail: String?
      let userPrincipalName: String?
    }
    let user = try JSONDecoder().decode(MicrosoftUser.self, from: meData)
    let mail = user.mail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let upn = user.userPrincipalName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let email = mail.isEmpty ? upn : mail
    guard !email.isEmpty else {
      throw SocialOAuthError.providerError("Sign in with an Outlook or Microsoft 365 account that has a mailbox address.")
    }
    let displayName = {
      let name = user.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return name.isEmpty ? email : name
    }()

    let granted = token.scopeList.isEmpty ? scopes : token.scopeList
    let hasSend = granted.contains {
      $0.caseInsensitiveCompare("Mail.Send") == .orderedSame || $0.lowercased().hasSuffix("/mail.send")
    }

    return OAuthAuthorizationResult(
      platform: .outlook,
      remoteAccountID: user.id,
      handle: email,
      displayName: displayName,
      accountKind: "Outlook",
      accessToken: token.accessToken,
      refreshToken: token.refreshToken,
      expiresAt: token.expiresAt,
      grantedScopes: granted,
      publishingPermission: hasSend ? .direct : .missingPermission,
      analyticsPermission: .noAccess
    )
  }

  // MARK: - Stateless Companion Broker (Threads, Instagram, Facebook, LinkedIn, TikTok)

  @MainActor
  private static func authorizeViaBroker(
    platform: PublishingPlatform,
    grantPublishing: Bool,
    grantAnalytics: Bool
  ) async throws -> OAuthAuthorizationResult {
    let base = OAuthAppConfig.brokerBaseURL
    let pkce = OAuthPKCEHelper.generatePKCE()

    var startComps = URLComponents(string: "\(base)/api/oauth/\(platform.rawValue)/start")
    startComps?.queryItems = [
      URLQueryItem(name: "state", value: pkce.state),
      URLQueryItem(name: "code_challenge", value: pkce.challenge),
      URLQueryItem(name: "grant_publishing", value: grantPublishing ? "1" : "0"),
      URLQueryItem(name: "grant_analytics", value: grantAnalytics ? "1" : "0"),
      URLQueryItem(name: "app_redirect", value: OAuthAppConfig.callbackURI),
    ]
    guard let startURL = startComps?.url else {
      throw SocialOAuthError.invalidConfiguration("Invalid OAuth broker URL: \(base)")
    }

    let callbackURL = try await runWebAuthSession(url: startURL, callbackScheme: OAuthAppConfig.callbackScheme)
    let code = try extractCode(from: callbackURL, expectedState: pkce.state)

    guard let exchangeURL = URL(string: "\(base)/api/oauth/\(platform.rawValue)/exchange") else {
      throw SocialOAuthError.invalidConfiguration("Invalid exchange URL.")
    }

    struct ExchangeBody: Encodable {
      let code: String
      let codeVerifier: String
      let grantPublishing: Bool
      let grantAnalytics: Bool
    }
    var req = URLRequest(url: exchangeURL)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONEncoder().encode(ExchangeBody(
      code: code,
      codeVerifier: pkce.verifier,
      grantPublishing: grantPublishing,
      grantAnalytics: grantAnalytics
    ))

    let (data, response) = try await URLSession.shared.data(for: req)
    try ensureHTTP2xx(response, data: data, context: "\(platform.displayName) token exchange")

    struct BrokerExchangeResponse: Decodable {
      let remoteAccountID: String
      let handle: String
      let displayName: String
      let accountKind: String
      let accessToken: String
      let refreshToken: String?
      let expiresIn: Int?
      let grantedScopes: [String]?
      let publishingPermission: String?
      let analyticsPermission: String?
    }
    let decoded = try JSONDecoder().decode(BrokerExchangeResponse.self, from: data)
    let expiresAt = decoded.expiresIn.map { Date.now.addingTimeInterval(TimeInterval($0)) }
    let pubPerm = decoded.publishingPermission.flatMap(AccountPublishingPermission.init(rawValue:))
      ?? (platform == .tiktok ? .auditPending : (grantPublishing ? .direct : .missingPermission))
    let analyticsPerm = decoded.analyticsPermission.flatMap(AccountAnalyticsPermission.init(rawValue:))
      ?? (grantAnalytics ? .active : .noAccess)

    return OAuthAuthorizationResult(
      platform: platform,
      remoteAccountID: decoded.remoteAccountID,
      handle: decoded.handle,
      displayName: decoded.displayName,
      accountKind: decoded.accountKind,
      accessToken: decoded.accessToken,
      refreshToken: decoded.refreshToken,
      expiresAt: expiresAt,
      grantedScopes: decoded.grantedScopes ?? [],
      publishingPermission: pubPerm,
      analyticsPermission: analyticsPerm
    )
  }

  // MARK: - Token Access & Automatic Refresh

  /// Returns a valid Bearer access token for a connected (non-simulated) account, refreshing if within 5 minutes of expiry.
  static func validAccessToken(for account: PublishingAccountSnapshot) async throws -> String {
    guard let current = OAuthPKCEHelper.accessToken(for: account.accessTokenKey) else {
      throw SocialOAuthError.missingAccessToken
    }
    if let expiresAt = account.tokenExpiresAt, expiresAt.timeIntervalSinceNow > 300 {
      return current
    }
    if account.tokenExpiresAt == nil {
      return current
    }

    // Attempt refresh
    guard let refreshed = try? await refreshToken(for: account) else {
      // If token hasn't actually expired yet, try using it once
      if let expiresAt = account.tokenExpiresAt, expiresAt.timeIntervalSinceNow > 0 {
        return current
      }
      throw SocialOAuthError.tokenRefreshFailed("Authorization expired. Please reconnect \(account.platform.displayName).")
    }
    Keychain.set(refreshed.accessToken, account: account.accessTokenKey)
    if let newRefresh = refreshed.refreshToken, !newRefresh.isEmpty {
      Keychain.set(newRefresh, account: account.refreshTokenKey)
    }
    return refreshed.accessToken
  }

  /// Refreshes an account's access token on the main actor and updates `tokenExpiresAt` in SwiftData.
  @MainActor
  static func refreshAccountIfNeeded(_ account: PublishingAccount) async -> Bool {
    guard !account.isSimulated else { return true }
    if let expiresAt = account.tokenExpiresAt, expiresAt.timeIntervalSinceNow > 300 {
      return true
    }
    let snapshot = PublishingAccountSnapshot(account)
    do {
      let refreshed = try await refreshToken(for: snapshot)
      OAuthPKCEHelper.storeTokens(for: account, accessToken: refreshed.accessToken, refreshToken: refreshed.refreshToken)
      account.tokenExpiresAt = refreshed.expiresAt
      account.lastVerifiedAt = .now
      return true
    } catch {
      if let expiresAt = account.tokenExpiresAt, expiresAt.timeIntervalSinceNow <= 0 {
        account.publishingPermission = .expired
        account.analyticsPermission = .expired
      }
      return false
    }
  }

  private static func refreshToken(for account: PublishingAccountSnapshot) async throws -> OAuthTokenPayload {
    switch account.platform {
    case .x:
      guard let refresh = OAuthPKCEHelper.refreshToken(for: account.refreshTokenKey) else {
        throw SocialOAuthError.tokenRefreshFailed("No X refresh token stored.")
      }
      let clientID = OAuthAppConfig.xClientID
      guard !clientID.isEmpty else { throw SocialOAuthError.missingClientID(.x) }
      return try await postFormToken(
        url: URL(string: "https://api.x.com/2/oauth2/token")!,
        params: [
          "refresh_token": refresh,
          "grant_type": "refresh_token",
          "client_id": clientID,
        ]
      )

    case .youtube:
      guard let refresh = OAuthPKCEHelper.refreshToken(for: account.refreshTokenKey) else {
        throw SocialOAuthError.tokenRefreshFailed("No Google refresh token stored.")
      }
      let clientID = OAuthAppConfig.youtubeClientID
      guard !clientID.isEmpty else { throw SocialOAuthError.missingClientID(.youtube) }
      var params: [String: String] = [
        "refresh_token": refresh,
        "grant_type": "refresh_token",
        "client_id": clientID,
      ]
      let secret = OAuthAppConfig.youtubeClientSecret
      if !secret.isEmpty { params["client_secret"] = secret }
      return try await postFormToken(url: URL(string: "https://oauth2.googleapis.com/token")!, params: params)

    case .gmail:
      guard let refresh = OAuthPKCEHelper.refreshToken(for: account.refreshTokenKey) else {
        throw SocialOAuthError.tokenRefreshFailed("No Gmail refresh token stored.")
      }
      let clientID = OAuthAppConfig.gmailClientID
      guard !clientID.isEmpty else { throw SocialOAuthError.missingClientID(.gmail) }
      var params: [String: String] = [
        "refresh_token": refresh,
        "grant_type": "refresh_token",
        "client_id": clientID,
      ]
      let secret = OAuthAppConfig.gmailClientSecret
      if !secret.isEmpty { params["client_secret"] = secret }
      return try await postFormToken(url: URL(string: "https://oauth2.googleapis.com/token")!, params: params)

    case .outlook:
      guard let refresh = OAuthPKCEHelper.refreshToken(for: account.refreshTokenKey) else {
        throw SocialOAuthError.tokenRefreshFailed("No Outlook refresh token stored.")
      }
      let clientID = OAuthAppConfig.outlookClientID
      guard !clientID.isEmpty else { throw SocialOAuthError.missingClientID(.outlook) }
      let tenant = try OAuthAppConfig.validatedOutlookTenantID()
      guard let tokenURL = URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token") else {
        throw SocialOAuthError.invalidConfiguration("Could not build Outlook token URL.")
      }
      return try await postFormToken(
        url: tokenURL,
        params: [
          "refresh_token": refresh,
          "grant_type": "refresh_token",
          "client_id": clientID,
          "scope": outlookScopes(grantSending: true).joined(separator: " "),
        ]
      )

    case .custom:
      throw SocialOAuthError.invalidConfiguration("Custom platforms use manual posting.")
    case .threads, .instagram, .facebook, .linkedin, .tiktok:
      let base = OAuthAppConfig.brokerBaseURL
      guard let url = URL(string: "\(base)/api/oauth/\(account.platform.rawValue)/refresh") else {
        throw SocialOAuthError.invalidConfiguration("Invalid refresh URL.")
      }
      let refresh = OAuthPKCEHelper.refreshToken(for: account.refreshTokenKey)
      let currentAccess = OAuthPKCEHelper.accessToken(for: account.accessTokenKey)
      struct RefreshBody: Encodable {
        let refreshToken: String?
        let accessToken: String?
      }
      var req = URLRequest(url: url)
      req.httpMethod = "POST"
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = try JSONEncoder().encode(RefreshBody(refreshToken: refresh, accessToken: currentAccess))
      let (data, response) = try await URLSession.shared.data(for: req)
      try ensureHTTP2xx(response, data: data, context: "\(account.platform.displayName) token refresh")
      struct BrokerRefreshResp: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int?
      }
      let decoded = try JSONDecoder().decode(BrokerRefreshResp.self, from: data)
      return OAuthTokenPayload(
        accessToken: decoded.accessToken,
        refreshToken: decoded.refreshToken ?? refresh,
        expiresIn: decoded.expiresIn,
        scope: nil
      )
    }
  }

  // MARK: - Helpers

  @MainActor
  private static func runWebAuthSession(url: URL, callbackScheme: String) async throws -> URL {
    #if os(iOS)
    guard let anchor = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive })?.keyWindow else {
      throw SocialOAuthError.invalidConfiguration("Open FineText to connect an account.")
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
          continuation.resume(throwing: SocialOAuthError.missingAuthorizationCode)
          return
        }
        continuation.resume(returning: callbackURL)
      }
      session.presentationContextProvider = provider
      session.prefersEphemeralWebBrowserSession = true
      if !session.start() {
        continuation.resume(throwing: SocialOAuthError.invalidConfiguration("Could not start ASWebAuthenticationSession."))
      }
    }
  }

  private static func extractCode(from callbackURL: URL, expectedState: String) throws -> String {
    guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
      throw SocialOAuthError.missingAuthorizationCode
    }
    let items = comps.queryItems ?? []
    if let err = items.first(where: { $0.name == "error" })?.value {
      let desc = items.first(where: { $0.name == "error_description" })?.value ?? err
      throw SocialOAuthError.providerError(desc)
    }
    let state = items.first(where: { $0.name == "state" })?.value
    guard state == expectedState else {
      throw SocialOAuthError.stateMismatch
    }
    guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
      throw SocialOAuthError.missingAuthorizationCode
    }
    return code
  }

  private struct OAuthTokenPayload: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?
    let scope: String?

    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case refreshToken = "refresh_token"
      case expiresIn = "expires_in"
      case scope
    }

    var expiresAt: Date? {
      expiresIn.map { Date.now.addingTimeInterval(TimeInterval($0)) }
    }

    var scopeList: [String] {
      scope?.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init) ?? []
    }
  }

  private static func postFormToken(url: URL, params: [String: String]) async throws -> OAuthTokenPayload {
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.httpBody = formURLEncoded(params)
    let (data, response) = try await URLSession.shared.data(for: req)
    try ensureHTTP2xx(response, data: data, context: "OAuth token exchange")
    return try JSONDecoder().decode(OAuthTokenPayload.self, from: data)
  }

  private static func formURLEncoded(_ params: [String: String]) -> Data {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "+&=")
    let encoded = params.map { key, value in
      let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
      let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
      return "\(k)=\(v)"
    }.joined(separator: "&")
    return Data(encoded.utf8)
  }

  private static func ensureHTTP2xx(_ response: URLResponse, data: Data, context: String) throws {
    guard let http = response as? HTTPURLResponse else {
      throw SocialOAuthError.tokenExchangeFailed("\(context): invalid HTTP response.")
    }
    guard (200...299).contains(http.statusCode) else {
      let body = String(data: data.prefix(500), encoding: .utf8) ?? ""
      throw SocialOAuthError.tokenExchangeFailed("\(context) (HTTP \(http.statusCode)): \(body)")
    }
  }
}
