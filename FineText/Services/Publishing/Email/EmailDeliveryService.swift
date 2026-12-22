import Foundation

struct EmailMessage: Sendable, Equatable {
  let to: [String]
  let cc: [String]
  let bcc: [String]
  let subject: String
  let body: String

  init(to: [String], cc: [String] = [], bcc: [String] = [], subject: String, body: String) {
    self.to = to
    self.cc = cc
    self.bcc = bcc
    self.subject = subject
    self.body = body
  }
}

struct EmailSendReceipt: Sendable, Equatable {
  let platform: PublishingPlatform
  let accountID: UUID
  let fromAddress: String
  let to: [String]
  let subject: String
  let remoteMessageID: String
  let sentAt: Date
}

enum EmailDeliveryError: LocalizedError, Sendable, Equatable {
  case missingAccount
  case ambiguousAccount
  case accountUnavailable
  case unsupportedProvider(PublishingPlatform)
  case authorizationExpired(String)
  case missingRecipients
  case invalidRecipient(String)
  case emptyBody
  case rejected(String)
  case networkAmbiguous(String)

  var errorDescription: String? {
    switch self {
    case .missingAccount:
      return "Connect a Gmail or Outlook account in Accounts before running Send Email."
    case .ambiguousAccount:
      return "Multiple email accounts are connected. Choose which account to send from in the Step Inspector."
    case .accountUnavailable:
      return "The selected email account is no longer connected. Choose another account in the Step Inspector."
    case .unsupportedProvider(let platform):
      return "\(platform.displayName) cannot send email."
    case .authorizationExpired(let detail):
      return detail
    case .missingRecipients:
      return "Enter at least one recipient email address in To."
    case .invalidRecipient(let addr):
      return "Invalid email address: \(addr)"
    case .emptyBody:
      return "Email body is empty."
    case .rejected(let detail):
      return detail
    case .networkAmbiguous(let detail):
      return "Connection interrupted before confirmation: \(detail). Check your Sent folder before resending."
    }
  }
}

/// Shared validation, MIME/Graph encoding, and multi-account email dispatch for Gmail and Outlook.
enum EmailDeliveryService {
  typealias TokenProvider = @Sendable (PublishingAccountSnapshot) async throws -> String

  static func parseRecipients(_ raw: String?) throws -> [String] {
    guard let raw else { return [] }
    let tokens = raw
      .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }

    var seen = Set<String>()
    var validated: [String] = []
    for addr in tokens {
      guard isValidEmailAddress(addr) else {
        throw EmailDeliveryError.invalidRecipient(addr)
      }
      let key = addr.lowercased()
      if seen.insert(key).inserted {
        validated.append(addr)
      }
    }
    return validated
  }

  static func isValidEmailAddress(_ address: String) -> Bool {
    guard !address.isEmpty,
          !address.contains(where: { $0.isWhitespace || $0 == "\r" || $0 == "\n" || $0 == "<" || $0 == ">" }) else {
      return false
    }
    let parts = address.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return false }
    let local = parts[0]
    let domain = parts[1]
    guard !local.isEmpty, !domain.isEmpty,
          domain.contains("."),
          !domain.hasPrefix("."),
          !domain.hasSuffix("."),
          !domain.contains("..") else {
      return false
    }
    return true
  }

  static func resolveSubject(explicit: String?, draftTitle: String, body: String) -> String {
    let candidates: [String] = [
      explicit ?? "",
      draftTitle,
      body.split(whereSeparator: \.isNewline).first.map(String.init) ?? "",
    ]
    for candidate in candidates {
      let cleaned = sanitizeHeaderValue(candidate)
      if !cleaned.isEmpty {
        return String(cleaned.prefix(140))
      }
    }
    return "Message from FineText"
  }

  static func buildMessage(for step: WorkflowStepDefinition, draftTitle: String, body: String) throws -> EmailMessage {
    let to = try parseRecipients(step.emailTo)
    guard !to.isEmpty else { throw EmailDeliveryError.missingRecipients }
    let cc = try parseRecipients(step.emailCc)
    let bcc = try parseRecipients(step.emailBcc)
    let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedBody.isEmpty else { throw EmailDeliveryError.emptyBody }
    let subject = resolveSubject(explicit: step.emailSubject, draftTitle: draftTitle, body: trimmedBody)
    return EmailMessage(to: to, cc: cc, bcc: bcc, subject: subject, body: trimmedBody)
  }

  /// Resolves an email account by explicit ID or sole connected email account (same multi-account rules as X).
  @MainActor
  static func resolveAccount(id: UUID?, in accounts: [PublishingAccount]) throws -> PublishingAccount {
    let emailAccounts = accounts.filter { $0.platform.isEmail }
    if let id {
      guard let match = emailAccounts.first(where: { $0.id == id }) else {
        throw EmailDeliveryError.accountUnavailable
      }
      return match
    }
    if emailAccounts.isEmpty {
      throw EmailDeliveryError.missingAccount
    }
    if emailAccounts.count == 1 {
      return emailAccounts[0]
    }
    throw EmailDeliveryError.ambiguousAccount
  }

  static func send(
    _ message: EmailMessage,
    account: PublishingAccountSnapshot,
    session: URLSession = .shared,
    tokenProvider: TokenProvider? = nil
  ) async throws -> EmailSendReceipt {
    switch account.platform {
    case .gmail:
      return try await GmailPublishingConnector.sendEmail(
        message,
        account: account,
        session: session,
        tokenProvider: tokenProvider
      )
    case .outlook:
      return try await OutlookPublishingConnector.sendEmail(
        message,
        account: account,
        session: session,
        tokenProvider: tokenProvider
      )
    default:
      throw EmailDeliveryError.unsupportedProvider(account.platform)
    }
  }

  // MARK: - RFC 2822 / MIME (Gmail) & Microsoft Graph (Outlook) Encoders

  static func encodeRFC2047Subject(_ subject: String) -> String {
    let cleaned = sanitizeHeaderValue(subject)
    let isPureASCII = cleaned.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value <= 126 }
    if isPureASCII { return cleaned }
    return "=?UTF-8?B?\(Data(cleaned.utf8).base64EncodedString())?="
  }

  /// Builds a Gmail API v1 base64url-encoded RFC 2822 UTF-8 email message.
  static func buildGmailRawMessage(from: String, message: EmailMessage) -> String {
    var headers: [String] = []
    let cleanFrom = sanitizeHeaderValue(from)
    if !cleanFrom.isEmpty {
      headers.append("From: \(cleanFrom)")
    }
    headers.append("To: \(message.to.map(sanitizeHeaderValue).joined(separator: ", "))")
    if !message.cc.isEmpty {
      headers.append("Cc: \(message.cc.map(sanitizeHeaderValue).joined(separator: ", "))")
    }
    if !message.bcc.isEmpty {
      headers.append("Bcc: \(message.bcc.map(sanitizeHeaderValue).joined(separator: ", "))")
    }
    headers.append("Subject: \(encodeRFC2047Subject(message.subject))")
    headers.append("MIME-Version: 1.0")
    headers.append("Content-Type: text/plain; charset=\"UTF-8\"")
    headers.append("Content-Transfer-Encoding: base64")

    let bodyBase64 = Data(message.body.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
    let mime = headers.joined(separator: "\r\n") + "\r\n\r\n" + bodyBase64
    return Data(mime.utf8)
      .base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// Builds the Microsoft Graph `/v1.0/me/sendMail` JSON payload.
  static func buildOutlookPayload(message: EmailMessage) -> [String: Any] {
    func recipients(_ list: [String]) -> [[String: Any]] {
      list.map { ["emailAddress": ["address": $0]] }
    }
    var msg: [String: Any] = [
      "subject": sanitizeHeaderValue(message.subject),
      "body": [
        "contentType": "Text",
        "content": message.body,
      ],
      "toRecipients": recipients(message.to),
    ]
    if !message.cc.isEmpty {
      msg["ccRecipients"] = recipients(message.cc)
    }
    if !message.bcc.isEmpty {
      msg["bccRecipients"] = recipients(message.bcc)
    }
    return [
      "message": msg,
      "saveToSentItems": true,
    ]
  }

  static func mailtoURL(to: [String], cc: [String] = [], bcc: [String] = [], subject: String, body: String) -> URL? {
    guard !to.isEmpty else { return nil }
    var comps = URLComponents()
    comps.scheme = "mailto"
    comps.path = to.joined(separator: ",")
    var items: [URLQueryItem] = []
    if !cc.isEmpty { items.append(URLQueryItem(name: "cc", value: cc.joined(separator: ","))) }
    if !bcc.isEmpty { items.append(URLQueryItem(name: "bcc", value: bcc.joined(separator: ","))) }
    if !subject.isEmpty { items.append(URLQueryItem(name: "subject", value: subject)) }
    if !body.isEmpty { items.append(URLQueryItem(name: "body", value: body)) }
    comps.queryItems = items.isEmpty ? nil : items
    return comps.url
  }

  private static func sanitizeHeaderValue(_ value: String) -> String {
    value
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
