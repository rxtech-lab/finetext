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
  /// The step this post belongs to: its Compose Post step, or the rewrite that starts its card.
  var rewriteStepID: UUID?
  var destinationAlias: String?
  var publishURL: String?

  var manualWordLimit: Int?
  var rewriteTone: String?
  var blogData: Data?
  var customPlatformData: Data?
  var customPlatform: CustomPlatform? {
    get { customPlatformData.flatMap { try? JSONDecoder().decode(CustomPlatform.self, from: $0) } }
    set { customPlatformData = newValue.flatMap { try? JSONEncoder().encode($0) } }
  }
  var destinationSymbol: String { customPlatform?.icon ?? platform.symbolName }
  var destinationName: String { destinationAlias ?? customPlatform?.choice(lastPresetID).name ?? platform.displayName }
  var isManual: Bool { platform == .custom && publishURL == nil }
  var supportsBrowser: Bool { publishURL != nil || platform.supportsBrowserShare }
  var captionLimit: Int? {
    if platform == .custom { return customPlatform?.choice(lastPresetID).characterLimit }
    guard publishURL == nil else { return nil }
    if platform == .x && lastPresetID == "xLongPost" { return 25_000 }
    return platform.characterLimit
  }

  var title = ""
  var caption = ""
  /// A per-post snapshot. Editing a draft's sources must not silently change an approved post.
  var referenceList: String?
  var descriptionText = ""
  var hashtagsRaw = ""
  var visibilityRaw = PostVisibility.publicPost.rawValue
  /// Ordered comma-separated `MediaAsset` UUIDs attached to this post (also defines carousel order).
  var mediaAssetIDsRaw = ""
  var thumbnailAssetID: UUID?
  /// Step outputs picked in Composer. Nil uses the choice saved in the flow.
  var titleStepID: UUID?
  var captionStepID: UUID?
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

  /// Keep the editable caption independent of the optional list, including during rewrites and reruns.
  var outputCaption: String { Self.outputCaption(caption, references: referenceList) }

  /// Older posts may repeat the original caption in the description.
  var outputDescription: String {
    referenceList != nil && descriptionText.trimmed == caption.trimmed ? "" : descriptionText
  }

  static func outputCaption(_ caption: String, references: String?) -> String {
    guard let references, !references.isEmpty, !caption.trimmed.hasSuffix(references) else { return caption }
    return caption.trimmed.isEmpty ? references : caption + "\n\n" + references
  }

  /// Stable content fingerprint used to lock published receipts and detect post-publish edits.
  var contentHash: String {
    var payload = [
      platformRaw,
      title,
      outputCaption,
      outputDescription,
      hashtagsRaw,
      visibilityRaw,
      mediaAssetIDsRaw,
      thumbnailAssetID?.uuidString ?? "",
    ].joined(separator: "\u{1F}")
    if platform == .flowcyBlog {
      // Server identity and revision metadata change on publish, the approved content does not.
      var content = blogDocument
      content.id = nil
      content.revision = nil
      content.publishedAt = nil
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      payload += "\u{1F}" + ((try? encoder.encode(content))?.base64EncodedString() ?? "")
    }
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
