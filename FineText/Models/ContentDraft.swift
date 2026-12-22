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

/// Session-only selections. Composer follows the last editor until it picks its own draft.
struct StudioDraftSelections {
  struct Selection {
    var draftID: UUID?
    var workflowID: UUID?
  }

  var drafts = Selection()
  var flows = Selection()
  var composer = Selection()
  var mediaDraftID: UUID?
  var analyticsDraftID: UUID?
  enum Editor { case drafts, flows, composer }
  var editor: Editor = .drafts

  var active: Selection {
    get {
      switch editor {
      case .drafts: drafts
      case .flows: flows
      case .composer: composer
      }
    }
    set {
      switch editor {
      case .drafts: drafts = newValue
      case .flows: flows = newValue
      case .composer: composer = newValue
      }
    }
  }

  mutating func selectComposerDraft(_ draft: ContentDraft) {
    composer = Selection(draftID: draft.id, workflowID: draft.selectedWorkflowID)
    editor = .composer
  }

  mutating func selectDraft(_ draft: ContentDraft) {
    drafts = Selection(draftID: draft.id, workflowID: draft.selectedWorkflowID)
  }

  /// Keep the current flow and any unsaved steps when switching inputs.
  mutating func selectFlowDraft(_ draft: ContentDraft) {
    flows.draftID = draft.id
  }

  /// Initialize empty selections and replace deleted drafts without following list reordering.
  mutating func reconcile(with available: [ContentDraft]) {
    let first = available.first
    if !available.contains(where: { $0.id == drafts.draftID }) {
      drafts = Selection(draftID: first?.id, workflowID: first?.selectedWorkflowID)
    }
    if !available.contains(where: { $0.id == composer.draftID }) {
      composer = drafts
    }
    if !available.contains(where: { $0.id == mediaDraftID }) {
      mediaDraftID = nil
    }
    if !available.contains(where: { $0.id == analyticsDraftID }) {
      analyticsDraftID = nil
    }
    if !available.contains(where: { $0.id == flows.draftID }) {
      flows.draftID = first?.id
      if flows.workflowID == nil { flows.workflowID = first?.selectedWorkflowID }
    }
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
