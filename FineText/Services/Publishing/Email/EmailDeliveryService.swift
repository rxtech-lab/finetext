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

/// Shared validation and multi-account email dispatch for Gmail and Outlook.
enum EmailDeliveryService {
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

  static func send(_ message: EmailMessage, account: PublishingAccountSnapshot) async throws -> EmailSendReceipt {
    guard account.platform.isEmail else { throw EmailDeliveryError.unsupportedProvider(account.platform) }
    guard account.publishingPermission.canDirectPublish else {
      throw EmailDeliveryError.authorizationExpired("Reconnect this account to send email.")
    }
    struct Delivery: Decodable {
      let remoteMessageID: String
      let fromAddress: String
    }
    let delivery: Delivery
    if account.isSimulated {
      delivery = Delivery(remoteMessageID: "sim_\(UUID())", fromAddress: account.handle)
    } else {
      var body: [String: Any] = try PostServer.identity(account)
      body["action"] = "email"
      body["to"] = message.to
      body["cc"] = message.cc
      body["bcc"] = message.bcc
      body["subject"] = message.subject
      body["body"] = message.body
      do {
        delivery = try await PostServer.request(body)
      } catch let error as PostServer.Failure where [401, 403].contains(error.status) {
        throw EmailDeliveryError.authorizationExpired(error.message)
      } catch let error as PostServer.Failure where error.status < 500 {
        throw EmailDeliveryError.rejected(error.message)
      } catch {
        throw EmailDeliveryError.networkAmbiguous(error.localizedDescription)
      }
    }
    return EmailSendReceipt(platform: account.platform, accountID: account.id, fromAddress: delivery.fromAddress,
                            to: message.to, subject: message.subject, remoteMessageID: delivery.remoteMessageID, sentAt: .now)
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
