import Foundation

struct OutlookPublishingConnector: PublishingConnector {
  let platform: PublishingPlatform = .outlook

  var capabilities: ConnectorCapabilities {
    ConnectorCapabilities(
      platform: .outlook,
      supportedMediaKinds: [],
      requiresCompanionBackend: true,
      requiresHostedMedia: false,
      isMetered: false,
      availabilityNote: "Send email from a connected account through the FineText server.",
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
    postID: UUID,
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
}
