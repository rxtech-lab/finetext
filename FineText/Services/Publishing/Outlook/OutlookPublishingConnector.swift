import Foundation

/// Microsoft Graph Outlook connector: direct Microsoft Entra desktop OAuth PKCE for sending email from one or more Outlook accounts.
struct OutlookPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .outlook

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .outlook,
      supportedMediaKinds: [],
      requiresCompanionBackend: false,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Direct desktop Microsoft OAuth PKCE (no backend required). Sends email via Microsoft Graph Mail.Send.",
      oauthAuthorizeURL: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
      officialDocsURL: "https://learn.microsoft.com/en-us/graph/api/user-sendmail",
      nativeMetrics: MetricKey.nativeKeys(for: .outlook)
    )
  }

  func validate(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot?
  ) -> [CompositionValidationIssue] {
    var issues: [CompositionValidationIssue] = []
    if let account, !account.publishingPermission.canDirectPublish {
      issues.append(.init(
        severity: .blocker,
        code: "auth",
        message: "Outlook account '\(account.handle)' is not authorized to send email (\(account.publishingPermission.displayName)).",
        suggestedAction: "Reconnect Outlook"
      ))
    }
    if composition.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      issues.append(.init(severity: .blocker, code: "empty", message: "Email body is empty.", suggestedAction: "Add Body"))
    }
    return issues
  }

  func publish(
    composition: PlatformCompositionSnapshot,
    mediaAssets: [MediaAssetSnapshot],
    account: PublishingAccountSnapshot,
    idempotencyKey: String
  ) async throws -> PublishOutcome {
    PublishOutcome(
      state: .rejected,
      remotePostID: nil,
      remotePostURL: nil,
      errorMessage: "Use the Send Email step in Flows to choose recipients and send via Outlook."
    )
  }

  func checkStatus(
    attemptID: UUID,
    idempotencyKey: String,
    remotePostID: String?,
    account: PublishingAccountSnapshot
  ) async throws -> PublishOutcome {
    PublishOutcome(
      state: remotePostID == nil ? .needsVerification : .published,
      remotePostID: remotePostID,
      remotePostURL: nil,
      errorMessage: nil
    )
  }

  func fetchAnalytics(
    remotePostID: String,
    hoursSincePublish: Double,
    account: PublishingAccountSnapshot
  ) async throws -> AnalyticsFetchOutcome {
    AnalyticsFetchOutcome(
      metrics: [:],
      periodKind: .cumulative,
      remoteStatus: .live,
      analyticsState: .unavailable,
      isProcessing: false,
      errorMessage: "Email providers do not expose post analytics."
    )
  }

  // MARK: - Direct Microsoft Graph SendMail

  static func sendEmail(
    _ message: EmailMessage,
    account: PublishingAccountSnapshot,
    session: URLSession = .shared,
    tokenProvider: EmailDeliveryService.TokenProvider? = nil
  ) async throws -> EmailSendReceipt {
    guard account.platform == .outlook else {
      throw EmailDeliveryError.unsupportedProvider(account.platform)
    }
    guard account.publishingPermission.canDirectPublish else {
      throw EmailDeliveryError.authorizationExpired("Outlook account '\(account.handle)' needs permission to send email. Reconnect it in Accounts.")
    }

    if account.isSimulated {
      return EmailSendReceipt(
        platform: .outlook,
        accountID: account.id,
        fromAddress: account.handle,
        to: message.to,
        subject: message.subject,
        remoteMessageID: "outlook_sim_\(UUID().uuidString.prefix(10))",
        sentAt: .now
      )
    }

    let token: String
    do {
      token = try await (tokenProvider ?? SocialOAuthService.validAccessToken(for:))(account)
    } catch {
      throw EmailDeliveryError.authorizationExpired(error.localizedDescription)
    }

    let payload = EmailDeliveryService.buildOutlookPayload(message: message)
    var req = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/sendMail")!)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)

    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: req)
    } catch {
      throw EmailDeliveryError.networkAmbiguous(error.localizedDescription)
    }

    guard let http = response as? HTTPURLResponse else {
      throw EmailDeliveryError.networkAmbiguous("Invalid HTTP response from Microsoft Graph.")
    }
    if http.statusCode == 401 || http.statusCode == 403 {
      throw EmailDeliveryError.authorizationExpired(
        extractGraphError(data) ?? "Outlook authorization expired or lacks Mail.Send scope. Reconnect in Accounts."
      )
    }
    guard (200...299).contains(http.statusCode) else {
      throw EmailDeliveryError.rejected(
        extractGraphError(data) ?? "Microsoft Graph rejected the email (HTTP \(http.statusCode))."
      )
    }

    let requestID = http.value(forHTTPHeaderField: "request-id")
      ?? http.value(forHTTPHeaderField: "client-request-id")
      ?? "outlook_\(UUID().uuidString.prefix(10))"

    return EmailSendReceipt(
      platform: .outlook,
      accountID: account.id,
      fromAddress: account.handle,
      to: message.to,
      subject: message.subject,
      remoteMessageID: requestID,
      sentAt: .now
    )
  }

  private static func extractGraphError(_ data: Data) -> String? {
    struct GraphErr: Decodable {
      struct Inner: Decodable { let message: String?; let code: String? }
      let error: Inner?
    }
    if let inner = (try? JSONDecoder().decode(GraphErr.self, from: data))?.error {
      return inner.message ?? inner.code
    }
    return nil
  }
}
