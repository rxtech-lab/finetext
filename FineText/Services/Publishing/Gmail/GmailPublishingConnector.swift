import Foundation

/// Gmail API v1 connector: direct Google desktop OAuth PKCE for sending email from one or more Gmail accounts.
struct GmailPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .gmail

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .gmail,
      supportedMediaKinds: [],
      requiresCompanionBackend: false,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Direct desktop Google OAuth PKCE (no backend required). Sends email via Gmail API v1.",
      oauthAuthorizeURL: "https://accounts.google.com/o/oauth2/v2/auth",
      officialDocsURL: "https://developers.google.com/workspace/gmail/api/guides/sending",
      nativeMetrics: MetricKey.nativeKeys(for: .gmail)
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
        message: "Gmail account '\(account.handle)' is not authorized to send email (\(account.publishingPermission.displayName)).",
        suggestedAction: "Reconnect Gmail"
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
      errorMessage: "Use the Send Email step in Flows to choose recipients and send via Gmail."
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

  // MARK: - Direct Gmail API v1 Send

  static func sendEmail(
    _ message: EmailMessage,
    account: PublishingAccountSnapshot,
    session: URLSession = .shared,
    tokenProvider: EmailDeliveryService.TokenProvider? = nil
  ) async throws -> EmailSendReceipt {
    guard account.platform == .gmail else {
      throw EmailDeliveryError.unsupportedProvider(account.platform)
    }
    guard account.publishingPermission.canDirectPublish else {
      throw EmailDeliveryError.authorizationExpired("Gmail account '\(account.handle)' needs permission to send email. Reconnect it in Accounts.")
    }

    if account.isSimulated {
      return EmailSendReceipt(
        platform: .gmail,
        accountID: account.id,
        fromAddress: account.handle,
        to: message.to,
        subject: message.subject,
        remoteMessageID: "gmail_sim_\(UUID().uuidString.prefix(10))",
        sentAt: .now
      )
    }

    let token: String
    do {
      token = try await (tokenProvider ?? SocialOAuthService.validAccessToken(for:))(account)
    } catch {
      throw EmailDeliveryError.authorizationExpired(error.localizedDescription)
    }

    let raw = EmailDeliveryService.buildGmailRawMessage(from: account.handle, message: message)
    let payload: [String: String] = ["raw": raw]

    var req = URLRequest(url: URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")!)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONEncoder().encode(payload)

    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: req)
    } catch {
      throw EmailDeliveryError.networkAmbiguous(error.localizedDescription)
    }

    guard let http = response as? HTTPURLResponse else {
      throw EmailDeliveryError.networkAmbiguous("Invalid HTTP response from Gmail API.")
    }
    if http.statusCode == 401 || http.statusCode == 403 {
      throw EmailDeliveryError.authorizationExpired(
        extractGoogleError(data) ?? "Gmail authorization expired or lacks gmail.send scope. Reconnect in Accounts."
      )
    }
    guard (200...299).contains(http.statusCode) else {
      throw EmailDeliveryError.rejected(
        extractGoogleError(data) ?? "Gmail API rejected the email (HTTP \(http.statusCode))."
      )
    }

    struct GmailSendResponse: Decodable {
      let id: String?
    }
    let decoded = try? JSONDecoder().decode(GmailSendResponse.self, from: data)
    let messageID = decoded?.id ?? "gmail_\(UUID().uuidString.prefix(10))"

    return EmailSendReceipt(
      platform: .gmail,
      accountID: account.id,
      fromAddress: account.handle,
      to: message.to,
      subject: message.subject,
      remoteMessageID: messageID,
      sentAt: .now
    )
  }

  private static func extractGoogleError(_ data: Data) -> String? {
    struct GoogleErr: Decodable {
      struct Inner: Decodable { let message: String? }
      let error: Inner?
    }
    return (try? JSONDecoder().decode(GoogleErr.self, from: data))?.error?.message
  }
}
