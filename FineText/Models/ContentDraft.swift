import Foundation
import SwiftData

/// A content creation draft whose original text stays preserved independently of generated versions and edits.
@Model final class ContentDraft {
  var id = UUID()
  var title = ""
  var originalText = ""
  var createdAt = Date.now
  var updatedAt = Date.now
  var selectedWorkflowID: UUID?
  var selectedWorkflowVersionNumber: Int?
  /// Comma-separated `PublishingPlatform.rawValue` enabled for this draft's run ("Run for").
  var enabledPlatformsRaw = "x,linkedin,youtube"
  /// JSON-encoded temporary branch overrides (adding a branch in New Text does not mutate the saved flow).
  var temporaryBranchesData: Data?
  var latestRunID: UUID?
  /// Optional bridge to an existing legacy `RefinementSession`.
  var legacySessionID: UUID?
  var isArchived = false

  init(title: String = "", originalText: String = "", workflowID: UUID? = nil, enabledPlatforms: [PublishingPlatform] = [.x, .linkedin, .youtube]) {
    self.title = title
    self.originalText = originalText
    self.selectedWorkflowID = workflowID
    self.enabledPlatformsRaw = enabledPlatforms.map(\.rawValue).joined(separator: ",")
  }

  /// Visible plain text derived from the draft's canonical Markdown source.
  var plainText: String {
    DraftMarkdown.plainText(fromMarkdown: originalText)
  }

  var displayTitle: String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { return trimmed }
    let firstLine = plainText.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
    return firstLine.isEmpty ? "Untitled Draft" : String(firstLine.prefix(64))
  }

  var enabledPlatforms: [PublishingPlatform] {
    get {
      enabledPlatformsRaw
        .split(separator: ",")
        .compactMap { PublishingPlatform(rawValue: String($0)) }
    }
    set {
      var seen = Set<PublishingPlatform>()
      let unique = newValue.filter { seen.insert($0).inserted }
      enabledPlatformsRaw = unique.map(\.rawValue).joined(separator: ",")
    }
  }

  func removeFlowPlatforms(_ removed: Set<PublishingPlatform>) {
    let inherited = removed.subtracting(temporaryBranches.map(\.platform))
    if enabledPlatforms.contains(where: inherited.contains) {
      enabledPlatforms.removeAll(where: inherited.contains)
    }
  }

  var temporaryBranches: [TemporaryBranchOverride] {
    get {
      guard let temporaryBranchesData else { return [] }
      return (try? JSONDecoder().decode([TemporaryBranchOverride].self, from: temporaryBranchesData)) ?? []
    }
    set {
      temporaryBranchesData = try? JSONEncoder().encode(newValue)
    }
  }

  /// Exportable plain-text/markdown snapshot usable even during a temporary session.
  func exportMarkdown() -> String {
    let platforms = enabledPlatforms.map(\.displayName).joined(separator: ", ")
    return """
    # \(displayTitle)

    - Updated: \(updatedAt.ISO8601Format())
    - Platforms: \(platforms.isEmpty ? "None" : platforms)

    ## Original Text

    \(originalText)
    """
  }
}

struct TemporaryBranchOverride: Codable, Hashable, Identifiable, Sendable {
  var id = UUID()
  var platform: PublishingPlatform
  var languageCode: String?
  var customInstructions: String
  var includeMedia: Bool

  init(platform: PublishingPlatform, languageCode: String? = nil, customInstructions: String = "", includeMedia: Bool = false) {
    self.platform = platform
    self.languageCode = languageCode
    self.customInstructions = customInstructions
    self.includeMedia = includeMedia
  }
}
