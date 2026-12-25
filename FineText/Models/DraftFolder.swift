import Foundation
import SwiftData

/// A user-created folder for organizing drafts across devices.
@Model final class DraftFolder {
  var id = UUID()
  var name = ""
  var createdAt = Date.now
  var updatedAt = Date.now

  init(name: String = "") {
    self.name = Self.normalizedName(name)
  }

  var displayName: String {
    let trimmed = Self.normalizedName(name)
    return trimmed.isEmpty ? "Untitled Folder" : trimmed
  }

  static func normalizedName(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

struct DraftFolderGroup: Identifiable {
  let folder: DraftFolder
  let drafts: [ContentDraft]

  var id: UUID { folder.id }
}

/// Groups drafts by their folder while keeping drafts with missing or deleted folders visible in `ungrouped`.
struct DraftGrouping {
  let folders: [DraftFolderGroup]
  let ungrouped: [ContentDraft]

  var hasVisibleItems: Bool {
    !folders.isEmpty || !ungrouped.isEmpty
  }

  var totalDraftCount: Int {
    folders.reduce(0) { $0 + $1.drafts.count } + ungrouped.count
  }

  static func sortedFolders(_ folders: [DraftFolder]) -> [DraftFolder] {
    folders.sorted { lhs, rhs in
      let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
      if order != .orderedSame { return order == .orderedAscending }
      if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
      return lhs.id.uuidString < rhs.id.uuidString
    }
  }

  static func group(
    drafts: [ContentDraft],
    folders: [DraftFolder],
    query: String = ""
  ) -> DraftGrouping {
    let orderedFolders = sortedFolders(folders)
    let folderByID = Dictionary(uniqueKeysWithValues: orderedFolders.map { ($0.id, $0) })
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

    var buckets: [UUID: [ContentDraft]] = [:]
    var ungrouped: [ContentDraft] = []

    for draft in drafts {
      let folder = draft.folderID.flatMap { folderByID[$0] }
      if !trimmedQuery.isEmpty {
        let matchesDraft = draft.displayTitle.localizedStandardContains(trimmedQuery)
          || draft.plainText.localizedStandardContains(trimmedQuery)
          || draft.originalText.localizedStandardContains(trimmedQuery)
        let matchesFolder = folder?.displayName.localizedStandardContains(trimmedQuery) == true
        guard matchesDraft || matchesFolder else { continue }
      }
      if let folder {
        buckets[folder.id, default: []].append(draft)
      } else {
        ungrouped.append(draft)
      }
    }

    let groups: [DraftFolderGroup] = orderedFolders.compactMap { folder in
      let members = buckets[folder.id] ?? []
      if !trimmedQuery.isEmpty && members.isEmpty && !folder.displayName.localizedStandardContains(trimmedQuery) {
        return nil
      }
      return DraftFolderGroup(folder: folder, drafts: members)
    }

    return DraftGrouping(folders: groups, ungrouped: ungrouped)
  }
}

/// Namespaced string payload for SwiftUI drag-and-drop so arbitrary dropped text is ignored.
enum DraftDragPayload {
  private static let prefix = "finetext-draft:"

  static func encode(_ draftID: UUID) -> String {
    prefix + draftID.uuidString
  }

  static func decode(_ value: String) -> UUID? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix(prefix) else { return nil }
    return UUID(uuidString: String(trimmed.dropFirst(prefix.count)))
  }

  static func draftIDs(from items: [String]) -> [UUID] {
    var seen = Set<UUID>()
    var ids: [UUID] = []
    for item in items {
      guard let id = decode(item), seen.insert(id).inserted else { continue }
      ids.append(id)
    }
    return ids
  }
}
