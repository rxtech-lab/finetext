import Foundation
import SwiftData

/// Version 1 schema matches FineText's existing store prior to the studio workspace expansion.
enum FineTextSchemaV1: VersionedSchema {
  static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }

  static var models: [any PersistentModel.Type] {
    [
      RefinementSession.self,
      RewriteItem.self,
      TranslationItem.self,
      ImageItem.self,
      GenerationCharge.self,
    ]
  }
}

/// Version 2 schema preserves all V1 history/usage records and adds full workflow, media, publishing, and insights tables.
enum FineTextSchemaV2: VersionedSchema {
  static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }

  static var models: [any PersistentModel.Type] {
    [
      // V1 preserved models
      RefinementSession.self,
      RewriteItem.self,
      TranslationItem.self,
      ImageItem.self,
      GenerationCharge.self,
      // V2 studio models
      ContentDraft.self,
      DraftFolder.self,
      Workflow.self,
      WorkflowVersion.self,
      WorkflowRun.self,
      StepResult.self,
      ResearchReference.self,
      MediaAsset.self,
      PlatformComposition.self,
      PublishingAccount.self,
      PublicationAttempt.self,
      PublishedPost.self,
      MetricSnapshot.self,
      InsightReport.self,
      DraftVersion.self,
      DraftImage.self,
      AgentChatSession.self,
    ]
  }
}

enum FineTextMigrationPlan: SchemaMigrationPlan {
  static var schemas: [any VersionedSchema.Type] {
    [FineTextSchemaV1.self, FineTextSchemaV2.self]
  }

  static var stages: [MigrationStage] {
    [
      .lightweight(fromVersion: FineTextSchemaV1.self, toVersion: FineTextSchemaV2.self),
    ]
  }
}

enum StorageHealth: Equatable, Sendable {
  case persistent
  case temporary(reason: String)

  var isPersistent: Bool {
    if case .persistent = self { return true }
    return false
  }

  var statusLabel: String {
    switch self {
    case .persistent: "Saved locally"
    case .temporary: "Temporary session"
    }
  }
}

/// Opens the versioned SwiftData container, migrating legacy stores and reporting explicit storage health.
enum StudioPersistence {
  struct ContainerResult {
    let container: ModelContainer
    let health: StorageHealth
    /// Drafts and flows are mirrored to iCloud.
    var syncs = false
  }

  static var fullSchema: Schema {
    Schema(versionedSchema: FineTextSchemaV2.self)
  }

  /// Kept in their own store, the only one iCloud mirrors. Accounts, runs, media and history stay on the device.
  static var syncedModels: [any PersistentModel.Type] {
    [ContentDraft.self, DraftFolder.self, DraftVersion.self, DraftImage.self, Workflow.self, WorkflowVersion.self]
  }

  private static var localModels: [any PersistentModel.Type] {
    let synced = Set(syncedModels.map { ObjectIdentifier($0) })
    return FineTextSchemaV2.models.filter { !synced.contains(ObjectIdentifier($0)) }
  }

  /// Only a freshly allocated demo store may receive sample content. An empty
  /// user store can mean the user deliberately removed the last item.
  @MainActor static func openWorkspace(for session: FineTextSession, userStoreURL: URL? = nil) -> ContainerResult {
    switch session {
    case .normal:
      return makeContainer(url: userStoreURL, syncs: userStoreURL == nil && CloudSync.isAvailable)
    case .storageFailure:
      return makeContainer(simulatePersistentFailure: true)
    case .demo, .empty:
      let url = FileManager.default.temporaryDirectory.appending(path: "finetext-\(UUID().uuidString).store")
      let result = makeContainer(url: url)
      if session == .demo {
        StarterFlows.populateDemo(in: result.container.mainContext)
      }
      return result
    }
  }

  // Older versions wrote fixtures into the user store. Keep their rows intact
  // for historical references, but exclude them from live publishing and analytics.
  @MainActor static func accounts(in context: ModelContext, session: FineTextSession) throws -> [PublishingAccount] {
    let accounts = try context.fetch(FetchDescriptor<PublishingAccount>(sortBy: [SortDescriptor(\.connectedAt)]))
    return session == .demo ? accounts : accounts.filter { !$0.isSimulated }
  }

  @MainActor static func posts(in context: ModelContext, session: FineTextSession) throws -> [PublishedPost] {
    let posts = try context.fetch(FetchDescriptor<PublishedPost>(sortBy: [SortDescriptor(\.publishedAt, order: .reverse)]))
    guard session != .demo else { return posts }
    return posts.filter { post in
      if post.attemptID != nil || post.compositionID != nil { return true }
      switch post.platform {
      case .x: return !post.remotePostID.hasPrefix("demo_x_")
      case .linkedin: return post.remotePostID != "demo_li_1"
      case .instagram: return post.remotePostID != "demo_ig_1"
      case .youtube: return post.remotePostID != "demo_yt_1"
      case .medium: return !post.remotePostID.hasPrefix("demo_medium_")
      default: return true
      }
    }
  }

  /// Every configuration names its CloudKit database. The default would upload any store once the app has the entitlement.
  static func makeContainer(
    url: URL? = nil,
    simulatePersistentFailure: Bool = false,
    syncs: Bool = false
  ) -> ContainerResult {
    let schema = fullSchema
    func temporary(_ reason: String) -> ContainerResult {
      let memory = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
      return ContainerResult(container: try! ModelContainer(for: schema, configurations: [memory]), health: .temporary(reason: reason))
    }
    if simulatePersistentFailure { return temporary("Persistent storage is unavailable (simulated failure).") }

    let local = url ?? ModelConfiguration(schema: schema, cloudKitDatabase: .none).url
    let drafts = draftStoreURL(for: url)
    do {
      try separateDrafts(from: local, to: drafts)
    } catch {
      // Nothing has been removed from the original store, so keep using it on this device.
      do {
        let configuration = ModelConfiguration(schema: schema, url: local, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, migrationPlan: FineTextMigrationPlan.self, configurations: [configuration])
        return ContainerResult(container: container, health: .persistent)
      } catch {
        return temporary(error.localizedDescription)
      }
    }

    func open(_ database: ModelConfiguration.CloudKitDatabase) throws -> ModelContainer {
      try ModelContainer(for: schema, configurations: [
        ModelConfiguration("Local", schema: Schema(localModels), url: local, cloudKitDatabase: .none),
        ModelConfiguration("Drafts", schema: Schema(syncedModels), url: drafts, cloudKitDatabase: database),
      ])
    }
    if syncs, let container = try? open(.private(CloudSync.containerID)) {
      return ContainerResult(container: container, health: .persistent, syncs: true)
    }
    do {
      return ContainerResult(container: try open(.none), health: .persistent)
    } catch {
      return temporary(error.localizedDescription)
    }
  }

  static func draftStoreURL(for url: URL?) -> URL {
    guard let url else { return FineTextSession.supportDirectory.appending(path: "FineText/Drafts.store") }
    return url.deletingPathExtension().appendingPathExtension("drafts.store")
  }

  /// Earlier versions kept everything in one store. Back it up and copy the drafts and flows out once.
  /// The old rows stay behind, so a second copy would bring back drafts deleted since. A marker file prevents that.
  private static func separateDrafts(from local: URL, to drafts: URL) throws {
    let files = FileManager.default
    try files.createDirectory(at: drafts.deletingLastPathComponent(), withIntermediateDirectories: true)
    let marker = drafts.deletingPathExtension().appendingPathExtension("separated")
    guard !files.fileExists(atPath: marker.path) else { return }
    guard files.fileExists(atPath: local.path) else { return try Data().write(to: marker) }

    let backup = drafts.deletingPathExtension().appendingPathExtension("before-icloud")
    if !files.fileExists(atPath: backup.path) {
      let partial = backup.appendingPathExtension("partial")
      try? files.removeItem(at: partial)
      try files.createDirectory(at: partial, withIntermediateDirectories: true)
      let name = local.lastPathComponent
      for item in [name, name + "-wal", name + "-shm", ".\(local.deletingPathExtension().lastPathComponent)_SUPPORT"] {
        let source = local.deletingLastPathComponent().appending(path: item)
        if files.fileExists(atPath: source.path) { try files.copyItem(at: source, to: partial.appending(path: item)) }
      }
      try files.moveItem(at: partial, to: backup)
    }
    try autoreleasepool { try copyDrafts(from: local, to: drafts) }
    try Data().write(to: marker)
  }

  /// Saves once at the end, so an interrupted copy leaves nothing behind. Repeating it keeps the newer edit.
  private static func copyDrafts(from local: URL, to drafts: URL) throws {
    let schema = fullSchema, syncedSchema = Schema(syncedModels)
    let old = ModelContext(try ModelContainer(for: schema, configurations: [
      ModelConfiguration(schema: schema, url: local, cloudKitDatabase: .none),
    ]))
    let new = ModelContext(try ModelContainer(for: syncedSchema, configurations: [
      ModelConfiguration("Drafts", schema: syncedSchema, url: drafts, cloudKitDatabase: .none),
    ]))
    new.autosaveEnabled = false

    let copiedDrafts = Dictionary(try new.fetch(FetchDescriptor<ContentDraft>()).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    for draft in try old.fetch(FetchDescriptor<ContentDraft>()) {
      let existing = copiedDrafts[draft.id]
      if let existing, existing.updatedAt >= draft.updatedAt { continue }
      let copy = existing ?? ContentDraft()
      copy.id = draft.id
      copy.title = draft.title
      copy.originalText = draft.originalText
      copy.inlineImagesData = draft.inlineImagesData
      copy.referencesData = draft.referencesData
      copy.sourceRunID = draft.sourceRunID
      copy.sourceStepID = draft.sourceStepID
      copy.createdAt = draft.createdAt
      copy.updatedAt = draft.updatedAt
      copy.selectedWorkflowID = draft.selectedWorkflowID
      copy.selectedWorkflowVersionNumber = draft.selectedWorkflowVersionNumber
      copy.enabledPlatformsRaw = draft.enabledPlatformsRaw
      copy.temporaryBranchesData = draft.temporaryBranchesData
      copy.latestRunID = draft.latestRunID
      copy.legacySessionID = draft.legacySessionID
      copy.folderID = draft.folderID
      copy.isArchived = draft.isArchived
      if existing == nil { new.insert(copy) }
      copy.storeImages(draft.inlineImages, in: new)
    }

    let copiedFolders = Dictionary(try new.fetch(FetchDescriptor<DraftFolder>()).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    for folder in try old.fetch(FetchDescriptor<DraftFolder>()) {
      let existing = copiedFolders[folder.id]
      if let existing, existing.updatedAt >= folder.updatedAt { continue }
      let copy = existing ?? DraftFolder(name: folder.name)
      copy.id = folder.id
      copy.name = folder.name
      copy.createdAt = folder.createdAt
      copy.updatedAt = folder.updatedAt
      if existing == nil { new.insert(copy) }
    }

    let copiedVersions = Set(try new.fetch(FetchDescriptor<DraftVersion>()).map(\.id))
    for version in try old.fetch(FetchDescriptor<DraftVersion>()) where !copiedVersions.contains(version.id) {
      let copy = DraftVersion(draftID: version.draftID, number: version.number, title: version.title, text: version.text,
                              source: version.source, note: version.note, runID: version.runID)
      copy.id = version.id
      copy.sourceRaw = version.sourceRaw
      copy.createdAt = version.createdAt
      new.insert(copy)
    }

    let copiedFlows = Dictionary(try new.fetch(FetchDescriptor<Workflow>()).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    for flow in try old.fetch(FetchDescriptor<Workflow>()) {
      let existing = copiedFlows[flow.id]
      let copy = existing ?? Workflow(name: flow.name)
      if existing == nil { new.insert(copy) }
      if existing.map({ $0.updatedAt < flow.updatedAt }) ?? true {
        copy.id = flow.id
        copy.name = flow.name
        copy.summary = flow.summary
        copy.isStarter = flow.isStarter
        copy.isDeleted = flow.isDeleted
        copy.currentVersionNumber = flow.currentVersionNumber
        copy.createdAt = flow.createdAt
        copy.updatedAt = flow.updatedAt
        copy.lastUsedAt = flow.lastUsedAt
        copy.usageCount = flow.usageCount
      }
      let ids = Set(copy.versions.map(\.id))
      for version in flow.versions where !ids.contains(version.id) {
        let next = WorkflowVersion(workflowID: version.workflowID, versionNumber: version.versionNumber,
                                   changeNote: version.changeNote, steps: [])
        next.id = version.id
        next.createdAt = version.createdAt
        next.stepsData = version.stepsData
        next.edgesData = version.edgesData
        copy.versions.append(next)
      }
    }
    try new.save()
  }

  /// Two devices that save offline both use the next version number. Every device settles on the same new numbers.
  static func resolveVersionConflicts(in context: ModelContext) {
    let versions = (try? context.fetch(FetchDescriptor<DraftVersion>())) ?? []
    for group in Dictionary(grouping: versions, by: \.draftID).values where Set(group.map(\.number)).count < group.count {
      let ordered = group.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
      for (index, version) in ordered.enumerated() where version.number != index + 1 { version.number = index + 1 }
    }
    for flow in (try? context.fetch(FetchDescriptor<Workflow>())) ?? [] {
      // Runs refer to flow versions by number, so the earlier one keeps it.
      let ordered = flow.versions.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
      var used = Set<Int>(), highest = ordered.map(\.versionNumber).max() ?? 0, moved = false
      for version in ordered where !used.insert(version.versionNumber).inserted {
        highest += 1
        version.versionNumber = highest
        used.insert(highest)
        moved = true
      }
      // Never go back: the version this number refers to may still be on its way.
      let current = moved ? ordered.last?.versionNumber ?? highest : max(highest, flow.currentVersionNumber)
      if flow.currentVersionNumber != current { flow.currentVersionNumber = current }
    }
    if context.hasChanges { try? context.save() }
  }
}

/// Manages FineText's local copy of media assets so deleting external Film Studio files never breaks compositions.
enum ManagedMediaStore {
  /// Copy the original bytes without exposing the managed filename or replacing an earlier export.
  static func exportCopy(from source: URL, title: String, into directory: URL, captions: [URL] = []) throws -> URL {
    let ext = source.pathExtension
    var name = title.replacingOccurrences(of: "/", with: "-")
      .replacingOccurrences(of: ":", with: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if !ext.isEmpty, name.lowercased().hasSuffix("." + ext.lowercased()) {
      name.removeLast(ext.count + 1)
    }
    name = name.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    if name.isEmpty { name = "Video" }

    var number = 1
    while true {
      let base = number == 1 ? name : "\(name) \(number)"
      let destination = directory.appending(component: ext.isEmpty ? base : "\(base).\(ext)")
      // Use the same stem for the entire set so players can discover the subtitles.
      var copied: [URL] = []
      do {
        for file in [source] + captions {
          let target = file == source ? destination : directory.appending(component: base + "." + file.pathExtension)
          try FileManager.default.copyItem(at: file, to: target)
          copied.append(target)
        }
        return destination
      } catch {
        for file in copied { try? FileManager.default.removeItem(at: file) }
        guard (error as? CocoaError)?.code == .fileWriteFileExists else { throw error }
        number += 1
      }
    }
  }

  static var defaultDirectory: URL {
    FineTextSession.supportDirectory
      .appending(path: "FineText", directoryHint: .isDirectory)
      .appending(path: "Media", directoryHint: .isDirectory)
  }

  static func importFile(
    from sourceURL: URL,
    suggestedName: String? = nil,
    into directory: URL = defaultDirectory
  ) throws -> (relativePath: String, fileSize: Int64) {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let ext = sourceURL.pathExtension.isEmpty ? "dat" : sourceURL.pathExtension
    let base = (suggestedName ?? sourceURL.deletingPathExtension().lastPathComponent)
      .replacingOccurrences(of: "/", with: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanBase = base.isEmpty ? "media" : base
    let filename = "\(UUID().uuidString.prefix(8))-\(cleanBase).\(ext)"
    let destination = directory.appending(path: filename)
    try FileManager.default.copyItem(at: sourceURL, to: destination)
    let attrs = try FileManager.default.attributesOfItem(atPath: destination.path)
    let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
    return (filename, size)
  }

  static func storeData(
    _ data: Data,
    filenameBase: String,
    fileExtension: String,
    into directory: URL = defaultDirectory
  ) throws -> (relativePath: String, fileSize: Int64) {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let cleanBase = filenameBase
      .replacingOccurrences(of: "/", with: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let filename = "\(UUID().uuidString.prefix(8))-\(cleanBase.isEmpty ? "asset" : cleanBase).\(fileExtension)"
    let destination = directory.appending(path: filename)
    try data.write(to: destination, options: .atomic)
    return (filename, Int64(data.count))
  }
}
