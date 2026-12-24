import CoreData
import Foundation
import SwiftData

/// The store split behind iCloud sync. Nothing here connects to iCloud.
enum DraftSyncTests {
  @MainActor static func run(in directory: URL) throws {
    precondition(!CloudSync.isAvailable, "Tests must never reach iCloud")
    try verifySeparation(in: directory)
    try verifyImages(in: directory)
    try verifyConflicts(in: directory)
    try verifyRemoteDeletion(in: directory)
    try verifyCloudModels()
    print("PASS: draft store separation, backup, synced images and version conflicts")
  }

  @MainActor private static func verifySeparation(in directory: URL) throws {
    let url = directory.appending(path: "single.store")
    let drafts = StudioPersistence.draftStoreURL(for: url)
    let steps = StarterFlows.quickSocialPostSteps()
    let image = Data("image bytes".utf8), imageID = UUID()
    let draft = ContentDraft(title: "Before", originalText: "Text " + DraftImageReference.marker(imageID.uuidString))
    let draftID = draft.id
    try autoreleasepool {
      let schema = StudioPersistence.fullSchema
      let store = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)])
      let context = store.mainContext
      context.insert(draft)
      draft.inlineImagesData = try PropertyListEncoder().encode([imageID.uuidString: image])
      draft.references = [DraftReference(title: "Source", url: "https://example.com", quote: "", addedBy: .user)]
      draft.revise(text: draft.originalText + " more", source: .agent, in: context)
      let flow = Workflow(name: "Flow")
      context.insert(flow)
      flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: steps))
      flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 2, steps: Array(steps.dropLast())))
      flow.currentVersionNumber = 2
      draft.selectedWorkflowID = flow.id
      context.insert(PublishingAccount(platform: .x, handle: "@keep", displayName: "Keep"))
      context.insert(RefinementSession())
      try context.save()
    }

    // The second pass opens the separated stores again.
    for _ in 0..<2 {
      try autoreleasepool {
        let result = StudioPersistence.makeContainer(url: url)
        precondition(result.health.isPersistent && !result.syncs)
        let context = result.container.mainContext
        let saved = try context.fetch(FetchDescriptor<ContentDraft>())
        precondition(saved.count == 1 && saved[0].id == draftID && saved[0].title == "Before")
        precondition(saved[0].originalText.hasSuffix(" more") && saved[0].references.count == 1)
        precondition(saved[0].versions(in: context).map(\.number) == [2, 1])
        precondition(saved[0].inlineImages == [imageID.uuidString: image])
        precondition(saved[0].storedImages(in: context).map(\.data) == [image])
        let flows = try context.fetch(FetchDescriptor<Workflow>())
        precondition(flows.count == 1 && flows[0].versions.count == 2 && flows[0].id == saved[0].selectedWorkflowID)
        precondition(flows[0].currentVersion?.steps.count == steps.count - 1)
        let accounts = try context.fetchCount(FetchDescriptor<PublishingAccount>())
        let sessions = try context.fetchCount(FetchDescriptor<RefinementSession>())
        precondition(accounts == 1 && sessions == 1)
      }
    }

    // iCloud mirrors the draft store, so nothing else may end up in it.
    try autoreleasepool {
      let schema = StudioPersistence.fullSchema
      let store = ModelContext(try ModelContainer(for: schema, configurations: [
        ModelConfiguration(schema: schema, url: drafts, cloudKitDatabase: .none),
      ]))
      let accounts = try store.fetchCount(FetchDescriptor<PublishingAccount>())
      let sessions = try store.fetchCount(FetchDescriptor<RefinementSession>())
      let copied = try store.fetchCount(FetchDescriptor<ContentDraft>())
      precondition(accounts == 0 && sessions == 0 && copied == 1)
    }

    // Deleted drafts and flows stay deleted, although the first store still has the old rows.
    for pass in 0..<2 {
      try autoreleasepool {
        let container = StudioPersistence.makeContainer(url: url).container
        let context = container.mainContext
        let drafts = try context.fetch(FetchDescriptor<ContentDraft>()), flows = try context.fetch(FetchDescriptor<Workflow>())
        precondition(drafts.count == 1 - pass && flows.count == 1 - pass)
        drafts.forEach(context.delete)
        flows.forEach(context.delete)
        try context.save()
        let steps = try context.fetchCount(FetchDescriptor<WorkflowVersion>())
        precondition(steps == 0)
      }
    }

    let backup = drafts.deletingPathExtension().appendingPathExtension("before-icloud").appending(path: "single.store")
    try autoreleasepool {
      let schema = StudioPersistence.fullSchema
      let store = ModelContext(try ModelContainer(for: schema, configurations: [
        ModelConfiguration(schema: schema, url: backup, cloudKitDatabase: .none),
      ]))
      let kept = try store.fetch(FetchDescriptor<ContentDraft>())
      precondition(kept.count == 1 && kept[0].title == "Before", "The original store must be kept")
    }
  }

  @MainActor private static func verifyImages(in directory: URL) throws {
    let container = StudioPersistence.makeContainer(url: directory.appending(path: "images.store")).container
    let context = container.mainContext
    let key = UUID().uuidString, png = Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
    let draft = ContentDraft(originalText: DraftImageReference.marker(key))
    context.insert(draft)
    draft.replaceInlineImages([key: png])
    try context.save()
    let mapping = draft.inlineImagesData

    // Another device has the text and mapping but no file.
    try FileManager.default.removeItem(at: draft.imageDirectory)
    precondition(draft.inlineImages == [key: png] && FileManager.default.fileExists(atPath: draft.imageDirectory.path))

    // Nor the image yet. Editing must not drop it from the draft.
    try FileManager.default.removeItem(at: draft.imageDirectory)
    draft.deleteStoredImages(in: context)
    try context.save()
    precondition(draft.inlineImages.isEmpty)
    draft.replaceInlineImages([:])
    precondition(draft.inlineImagesData == mapping)
    context.insert(DraftImage(id: UUID(uuidString: key)!, draftID: draft.id, data: png))
    precondition(draft.inlineImages == [key: png])

    draft.originalText = ""
    draft.replaceInlineImages([:])
    precondition(draft.inlineImagesData == nil && draft.storedImages(in: context).isEmpty)
  }

  @MainActor private static func verifyConflicts(in directory: URL) throws {
    // Two devices receive the same records in different orders.
    let draftID = UUID(), flowID = UUID(), ids = (0..<4).map { _ in UUID() }
    var results: [[UUID: Int]] = [], currents: [UUID?] = []
    for (device, order) in [[0, 1, 2, 3], [3, 1, 0, 2]].enumerated() {
      let container = StudioPersistence.makeContainer(url: directory.appending(path: "conflict\(device).store")).container
      let context = container.mainContext
      let flow = Workflow(name: "Flow")
      flow.id = flowID
      flow.currentVersionNumber = 2
      context.insert(flow)
      for index in order {
        // 1 is shared. Device A saved 2 and 3, and device B saved its own 2 last.
        let number = [1, 2, 3, 2][index], date = Date(timeIntervalSince1970: Double(index))
        let version = DraftVersion(draftID: draftID, number: number, title: "", text: "\(index)", source: .user)
        version.id = ids[index]
        version.createdAt = date
        context.insert(version)
        let step = WorkflowVersion(workflowID: flowID, versionNumber: number, steps: [])
        step.id = ids[index]
        step.createdAt = date
        flow.versions.append(step)
      }
      try context.save()
      for _ in 0..<2 {
        StudioPersistence.resolveVersionConflicts(in: context)
        let versions = try context.fetch(FetchDescriptor<DraftVersion>(sortBy: [SortDescriptor(\.number)]))
        precondition(versions.map(\.text) == ["0", "1", "2", "3"] && versions.map(\.number) == [1, 2, 3, 4])
      }
      results.append(Dictionary(uniqueKeysWithValues: flow.versions.map { ($0.id, $0.versionNumber) }))
      currents.append(flow.currentVersion?.id)
    }
    precondition(results[0] == results[1] && Set(results[0].values).count == 4)
    precondition(results[0][ids[1]] == 2, "Runs refer to the earlier version by number")
    precondition(currents == [ids[3], ids[3]], "The newest save becomes the current version")
  }

  /// iCloud deletes a draft while the Mac still has it in a cached list.
  @MainActor private static func verifyRemoteDeletion(in directory: URL) throws {
    let container = StudioPersistence.makeContainer(url: directory.appending(path: "remote.store")).container
    let draft = ContentDraft(title: "Shared", originalText: "Text")
    container.mainContext.insert(draft)
    try container.mainContext.save()
    let remote = ModelContext(container)
    for other in try remote.fetch(FetchDescriptor<ContentDraft>()) { remote.delete(other) }
    try remote.save()
    RunLoop.main.run(until: .now + 0.2)
    precondition(draft.title == "Shared" && draft.displayTitle == "Shared")
    let left = try container.mainContext.fetchCount(FetchDescriptor<ContentDraft>())
    precondition(left == 0)
  }

  /// CloudKit rejects unique constraints, required relationships and required attributes without a default.
  @MainActor private static func verifyCloudModels() throws {
    let model = NSManagedObjectModel.makeManagedObjectModel(for: StudioPersistence.syncedModels)!
    for entity in model.entities {
      precondition(entity.uniquenessConstraints.isEmpty)
      for (name, attribute) in entity.attributesByName {
        precondition(attribute.isOptional || attribute.defaultValue != nil, "\(entity.name!).\(name) needs a default")
      }
      for (name, relationship) in entity.relationshipsByName {
        precondition(relationship.isOptional && relationship.inverseRelationship != nil, "\(entity.name!).\(name) must be optional")
      }
    }
  }
}
