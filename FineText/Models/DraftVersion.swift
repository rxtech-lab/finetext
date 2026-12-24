import Foundation
import SwiftData

enum DraftChangeSource: String, Codable, Sendable {
  case user, agent, flow, restore

  var title: String {
    switch self {
    case .user: "Your edits"
    case .agent: "Assistant"
    case .flow: "Flow"
    case .restore: "Restored"
    }
  }

  var symbolName: String {
    switch self {
    case .user: "pencil"
    case .agent: "sparkles"
    case .flow: "arrow.triangle.branch"
    case .restore: "arrow.uturn.backward"
    }
  }
}

/// A saved state of a draft. Versions are never edited, and restoring one adds another.
@Model final class DraftVersion {
  var id = UUID()
  var draftID = UUID()
  var number = 1
  var title = ""
  var text = ""
  var sourceRaw = DraftChangeSource.user.rawValue
  var note = ""
  var runID: UUID?
  var createdAt = Date.now

  init(draftID: UUID, number: Int, title: String, text: String, source: DraftChangeSource, note: String = "", runID: UUID? = nil) {
    self.draftID = draftID
    self.number = number
    self.title = title
    self.text = text
    self.sourceRaw = source.rawValue
    self.note = note
    self.runID = runID
  }

  var source: DraftChangeSource { DraftChangeSource(rawValue: sourceRaw) ?? .user }
}

extension ContentDraft {
  /// Newest first.
  func versions(in context: ModelContext, limit: Int? = nil) -> [DraftVersion] {
    let id = self.id
    var query = FetchDescriptor<DraftVersion>(predicate: #Predicate { $0.draftID == id },
                                              sortBy: [SortDescriptor(\.number, order: .reverse)])
    query.fetchLimit = limit
    return (try? context.fetch(query)) ?? []
  }

  /// Replaces the draft's content as a new version. Edits made since the last version are kept as their own first.
  /// Returns nil when nothing changes. The caller saves the context.
  @discardableResult
  func revise(title newTitle: String? = nil, text: String, source: DraftChangeSource, note: String = "",
              runID: UUID? = nil, in context: ModelContext) -> DraftVersion? {
    let newTitle = newTitle ?? title
    guard text != originalText || newTitle != title else { return nil }
    let last = versions(in: context, limit: 1).first
    var number = last?.number ?? 0
    let unsaved = last.map { $0.text != originalText || $0.title != title } ?? !originalText.isEmpty
    if unsaved {
      number += 1
      context.insert(DraftVersion(draftID: id, number: number, title: title, text: originalText, source: .user))
    }
    let version = DraftVersion(draftID: id, number: number + 1, title: newTitle, text: text, source: source, note: note, runID: runID)
    context.insert(version)
    title = newTitle
    originalText = text
    updatedAt = .now
    return version
  }

  func deleteVersions(in context: ModelContext) {
    for version in versions(in: context) { context.delete(version) }
  }
}

extension WorkflowRun {
  /// The text this run started from. A flow that updates its own draft must not take the result
  /// for a new source and repeat its earlier steps when it resumes.
  func sourceText(for draft: ContentDraft) -> String {
    let current = draft.textMarkdown
    guard draft.id == draftID, let context = draft.modelContext,
          let last = draft.versions(in: context, limit: 1).first, last.runID == id, last.text == draft.originalText,
          let source = frozenSteps.first(where: { $0.kind == .originalText }),
          let result = result(for: source.id), result.state == .completed else { return current }
    return result.outputText
  }
}
