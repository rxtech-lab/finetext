import Foundation
import SwiftData

enum PublicationState: String, CaseIterable, Codable, Sendable {
  case ready
  case uploading
  case processing
  case published
  case rejected
  case needsVerification
  case authorizationExpired

  var displayName: String {
    switch self {
    case .ready: "Ready"
    case .uploading: "Uploading"
    case .processing: "Processing"
    case .published: "Published"
    case .rejected: "Rejected"
    case .needsVerification: "Needs verification"
    case .authorizationExpired: "Authorization expired"
    }
  }

  var symbolName: String {
    switch self {
    case .ready: "checkmark.circle"
    case .uploading: "arrow.up.circle"
    case .processing: "clock.badge.checkmark"
    case .published: "checkmark.seal.fill"
    case .rejected: "exclamationmark.octagon.fill"
    case .needsVerification: "questionmark.circle.fill"
    case .authorizationExpired: "key.slash.fill"
    }
  }

  /// Automatic resubmission is strictly forbidden unless the previous attempt is a confirmed rejection.
  var allowsAutomaticRetry: Bool {
    self == .rejected
  }
}

/// Durable submission record written BEFORE contacting any remote publishing API.
@Model final class PublicationAttempt {
  var id = UUID()
  var compositionID = UUID()
  var draftID = UUID()
  var platformRaw = PublishingPlatform.x.rawValue
  var accountID = UUID()
  var approvedContentHash = ""
  var selectedMediaIDsRaw = ""
  var idempotencyKey = UUID().uuidString
  var stateRaw = PublicationState.ready.rawValue
  var uploadProgress: Double = 0
  var remotePostID: String?
  var remotePostURL: String?
  var errorMessage: String?
  var createdAt = Date.now
  var updatedAt = Date.now

  init(
    compositionID: UUID,
    draftID: UUID,
    platform: PublishingPlatform,
    accountID: UUID,
    approvedContentHash: String,
    selectedMediaIDs: [UUID],
    idempotencyKey: String = UUID().uuidString
  ) {
    self.compositionID = compositionID
    self.draftID = draftID
    self.platformRaw = platform.rawValue
    self.accountID = accountID
    self.approvedContentHash = approvedContentHash
    self.selectedMediaIDsRaw = selectedMediaIDs.map(\.uuidString).joined(separator: ",")
    self.idempotencyKey = idempotencyKey
  }

  var platform: PublishingPlatform {
    PublishingPlatform(rawValue: platformRaw) ?? .x
  }

  var state: PublicationState {
    get { PublicationState(rawValue: stateRaw) ?? .ready }
    set { stateRaw = newValue.rawValue; updatedAt = .now }
  }

  var selectedMediaIDs: [UUID] {
    selectedMediaIDsRaw.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
  }
}
