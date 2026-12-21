import CryptoKit
import Foundation
import SwiftData

enum PostVisibility: String, CaseIterable, Codable, Identifiable, Sendable {
  case publicPost = "public"
  case unlisted
  case privatePost = "private"
  case followersOnly

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .publicPost: "Public"
    case .unlisted: "Unlisted"
    case .privatePost: "Private"
    case .followersOnly: "Followers Only"
    }
  }
}

/// Destination-specific editable composition derived from a flow run or draft.
/// Editing one platform composition never alters other platforms or original generated assets.
@Model final class PlatformComposition {
  var id = UUID()
  var draftID = UUID()
  var runID: UUID?
  var platformRaw = PublishingPlatform.x.rawValue
  var accountID: UUID?
  var rewriteStepID: UUID?
  var destinationAlias: String?
  var publishURL: String?

  var destinationName: String { destinationAlias ?? platform.displayName }
  var supportsBrowser: Bool { publishURL != nil || platform.supportsBrowserShare }
  var captionLimit: Int? {
    guard publishURL == nil else { return nil }
    if platform == .x && lastPresetID == "xLongPost" { return 25_000 }
    return platform.characterLimit
  }

  var title = ""
  var caption = ""
  var descriptionText = ""
  var hashtagsRaw = ""
  var visibilityRaw = PostVisibility.publicPost.rawValue
  /// Ordered comma-separated `MediaAsset` UUIDs attached to this post (also defines carousel order).
  var mediaAssetIDsRaw = ""
  var thumbnailAssetID: UUID?
  var selectedForPublish = true
  var approvedContentHash: String?
  var revisionNumber = 1
  var isLockedAfterPublish = false
  var unresolvedClaimCount = 0
  var languageCode = "en"
  var translationTimingRaw = "none"
  var lastPresetID: String?
  var updatedAt = Date.now

  init(
    draftID: UUID,
    runID: UUID? = nil,
    platform: PublishingPlatform,
    title: String = "",
    caption: String = "",
    descriptionText: String = "",
    languageCode: String = "en",
    translationTimingRaw: String = "none"
  ) {
    self.draftID = draftID
    self.runID = runID
    self.platformRaw = platform.rawValue
    self.title = title
    self.caption = caption
    self.descriptionText = descriptionText
    self.languageCode = languageCode
    self.translationTimingRaw = translationTimingRaw
  }

  var platform: PublishingPlatform {
    get { PublishingPlatform(rawValue: platformRaw) ?? .x }
    set { platformRaw = newValue.rawValue }
  }

  var visibility: PostVisibility {
    get { PostVisibility(rawValue: visibilityRaw) ?? .publicPost }
    set { visibilityRaw = newValue.rawValue }
  }

  var mediaAssetIDs: [UUID] {
    get {
      mediaAssetIDsRaw.split(separator: ",").compactMap { UUID(uuidString: String($0)) }
    }
    set {
      var seen = Set<UUID>()
      let unique = newValue.filter { seen.insert($0).inserted }
      mediaAssetIDsRaw = unique.map(\.uuidString).joined(separator: ",")
    }
  }

  var hashtags: [String] {
    get {
      hashtagsRaw
        .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    }
    set {
      hashtagsRaw = newValue.joined(separator: " ")
    }
  }

  /// Stable content fingerprint used to lock published receipts and detect post-publish edits.
  var contentHash: String {
    let payload = [
      platformRaw,
      title,
      caption,
      descriptionText,
      hashtagsRaw,
      visibilityRaw,
      mediaAssetIDsRaw,
      thumbnailAssetID?.uuidString ?? "",
    ].joined(separator: "\u{1F}")
    let digest = SHA256.hash(data: Data(payload.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  /// Creates a new editable revision if the composition was already locked by a successful publication.
  func prepareForEdit() {
    if isLockedAfterPublish {
      revisionNumber += 1
      isLockedAfterPublish = false
      approvedContentHash = nil
    }
    updatedAt = .now
  }
}

struct CompositionValidationIssue: Identifiable, Hashable, Sendable {
  enum Severity: String, Sendable { case blocker, warning, info }
  let id = UUID()
  let severity: Severity
  let code: String
  let message: String
  let suggestedAction: String?
}
