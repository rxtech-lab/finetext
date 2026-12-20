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
  }

  static var fullSchema: Schema {
    Schema(versionedSchema: FineTextSchemaV2.self)
  }

  static func makeContainer(
    url: URL? = nil,
    simulatePersistentFailure: Bool = false
  ) -> ContainerResult {
    let schema = fullSchema
    if simulatePersistentFailure {
      let memConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
      let container = try! ModelContainer(for: schema, configurations: [memConfig])
      return ContainerResult(
        container: container,
        health: .temporary(reason: "Persistent storage is unavailable (simulated failure).")
      )
    }

    do {
      let configuration: ModelConfiguration
      if let url {
        configuration = ModelConfiguration(schema: schema, url: url)
      } else {
        configuration = ModelConfiguration(schema: schema)
      }
      // Attempt opening directly (SwiftData automatically performs lightweight additive migrations
      // from unversioned V1 stores that contain RefinementSession/RewriteItem/TranslationItem/ImageItem/GenerationCharge).
      let container = try ModelContainer(for: schema, configurations: [configuration])
      return ContainerResult(container: container, health: .persistent)
    } catch {
      // Fallback: try explicit migration plan if version metadata exists.
      do {
        let configuration: ModelConfiguration
        if let url {
          configuration = ModelConfiguration(schema: schema, url: url)
        } else {
          configuration = ModelConfiguration(schema: schema)
        }
        let container = try ModelContainer(
          for: schema,
          migrationPlan: FineTextMigrationPlan.self,
          configurations: [configuration]
        )
        return ContainerResult(container: container, health: .persistent)
      } catch let migrationError {
        let memConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try! ModelContainer(for: schema, configurations: [memConfig])
        return ContainerResult(
          container: container,
          health: .temporary(reason: migrationError.localizedDescription)
        )
      }
    }
  }
}

/// Manages FineText's local copy of media assets so deleting external Film Studio files never breaks compositions.
enum ManagedMediaStore {
  static var defaultDirectory: URL {
    URL.applicationSupportDirectory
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
