import Foundation
import SwiftData

/// Covers draft folder persistence, grouping, search filtering, orphan recovery, drag payloads, and store separation.
enum DraftFolderTests {
  @MainActor static func run(in directory: URL) throws {
    verifyDragPayload()
    verifyGroupingAndSearch()
    try verifyPersistenceAndStoreSeparation(in: directory)
    print("PASS: draft folder grouping, drag payload, persistence, deletion safety and store separation")
  }

  private static func verifyDragPayload() {
    let first = UUID(), second = UUID()
    let encodedFirst = DraftDragPayload.encode(first)
    let encodedSecond = DraftDragPayload.encode(second)
    precondition(DraftDragPayload.decode(encodedFirst) == first)
    precondition(DraftDragPayload.decode("  \(encodedSecond)\n") == second)
    precondition(DraftDragPayload.decode(first.uuidString) == nil, "Plain UUIDs without prefix must be ignored")
    precondition(DraftDragPayload.decode("Hello world") == nil)
    precondition(DraftDragPayload.decode("finetext-draft:not-a-uuid") == nil)
    precondition(
      DraftDragPayload.draftIDs(from: [encodedFirst, "noise", encodedSecond, encodedFirst]) == [first, second],
      "Payload decoding must preserve order, skip noise, and deduplicate"
    )
  }

  private static func verifyGroupingAndSearch() {
    let folderB = DraftFolder(name: "  Product Launch  ")
    let folderA = DraftFolder(name: "Campaigns")
    let emptyFolder = DraftFolder(name: "Empty Notes")
    let untitled = DraftFolder(name: "   ")
    precondition(folderB.displayName == "Product Launch")
    precondition(untitled.displayName == "Untitled Folder")

    let d1 = ContentDraft(title: "Announcement", originalText: "Big release", folderID: folderB.id)
    let d2 = ContentDraft(title: "Teaser", originalText: "Coming soon", folderID: folderB.id)
    let d3 = ContentDraft(title: "Standalone", originalText: "General thoughts")
    let orphaned = ContentDraft(title: "Orphaned", originalText: "Deleted folder elsewhere", folderID: UUID())

    let all = DraftGrouping.group(drafts: [d1, d2, d3, orphaned], folders: [folderB, folderA, emptyFolder])
    precondition(all.folders.map(\.folder.displayName) == ["Campaigns", "Empty Notes", "Product Launch"])
    precondition(all.folders[0].drafts.isEmpty)
    precondition(all.folders[1].drafts.isEmpty)
    precondition(all.folders[2].drafts.map(\.id) == [d1.id, d2.id])
    precondition(all.ungrouped.map(\.id) == [d3.id, orphaned.id], "Orphaned drafts must stay visible in ungrouped")

    let byText = DraftGrouping.group(drafts: [d1, d2, d3, orphaned], folders: [folderB, folderA, emptyFolder], query: "release")
    precondition(byText.folders.map(\.folder.id) == [folderB.id])
    precondition(byText.folders[0].drafts.map(\.id) == [d1.id])
    precondition(byText.ungrouped.isEmpty)

    let byFolderName = DraftGrouping.group(drafts: [d1, d2, d3, orphaned], folders: [folderB, folderA, emptyFolder], query: "empty")
    precondition(byFolderName.folders.map(\.folder.id) == [emptyFolder.id])
    precondition(byFolderName.ungrouped.isEmpty)

    let noMatch = DraftGrouping.group(drafts: [d1, d2, d3, orphaned], folders: [folderB, folderA, emptyFolder], query: "zzzz-no-match")
    precondition(!noMatch.hasVisibleItems)
  }

  @MainActor private static func verifyPersistenceAndStoreSeparation(in directory: URL) throws {
    let legacyURL = directory.appending(path: "folders-legacy.store")
    let folderID: UUID
    let draftID: UUID

    // Seed a single-store database with a folder and assigned draft to test migration into the synced Drafts store.
    do {
      let schema = StudioPersistence.fullSchema
      let container = try ModelContainer(for: schema, configurations: [
        ModelConfiguration(schema: schema, url: legacyURL, cloudKitDatabase: .none),
      ])
      let context = container.mainContext
      let folder = DraftFolder(name: "Q1 Launches")
      folderID = folder.id
      let draft = ContentDraft(title: "Release Notes", originalText: "Folder test body", folderID: folder.id)
      draftID = draft.id
      context.insert(folder)
      context.insert(draft)
      try context.save()
    }

    // Reopen via StudioPersistence so separation runs and verify folder + draft.folderID survive in the synced store.
    do {
      let result = StudioPersistence.makeContainer(url: legacyURL)
      precondition(result.health.isPersistent)
      let context = result.container.mainContext
      let folders = try context.fetch(FetchDescriptor<DraftFolder>())
      let drafts = try context.fetch(FetchDescriptor<ContentDraft>())
      precondition(folders.count == 1 && folders[0].id == folderID && folders[0].displayName == "Q1 Launches")
      precondition(drafts.count == 1 && drafts[0].id == draftID && drafts[0].folderID == folderID)

      // Deleting a folder must leave its drafts intact and ungrouped.
      for draft in drafts where draft.folderID == folders[0].id { draft.folderID = nil }
      context.delete(folders[0])
      try context.save()
    }

    // Reopen again to confirm folder deletion and draft preservation persisted.
    do {
      let result = StudioPersistence.makeContainer(url: legacyURL)
      let context = result.container.mainContext
      let folders = try context.fetch(FetchDescriptor<DraftFolder>())
      let drafts = try context.fetch(FetchDescriptor<ContentDraft>())
      precondition(folders.isEmpty)
      precondition(drafts.count == 1 && drafts[0].id == draftID && drafts[0].folderID == nil)
    }
  }
}
