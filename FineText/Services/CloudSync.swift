import CloudKit
import CoreData
import Foundation
import SwiftData

/// Follows the iCloud mirroring of drafts and flows. SwiftData does the syncing.
@MainActor @Observable final class CloudSync {
  enum Status: Equatable {
    case off, waiting, syncing
    case synced(Date)
    case failed(String)
  }

  static let shared = CloudSync()
  nonisolated static let containerID = "iCloud.app.rxlab.finetext"

  private(set) var status = Status.off
  /// Goes up after each import, so editors can pick up images that arrived after their text.
  private(set) var imports = 0
  @ObservationIgnored private var observer: (any NSObjectProtocol)?
  @ObservationIgnored private var context: ModelContext?
  @ObservationIgnored private var onImport: @MainActor () -> Void = {}

  /// CloudKit stops an app that lacks the entitlement, which unsigned builds and Mac releases without a profile do.
  nonisolated static var isAvailable: Bool {
    guard FineTextSession.current == .normal else { return false }
    #if os(macOS)
    guard let task = SecTaskCreateFromSelf(nil) else { return false }
    let containers = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-identifiers" as CFString, nil)
    return (containers as? [String])?.contains(containerID) == true
    #else
    return true
    #endif
  }

  func start(context: ModelContext, onImport: @escaping @MainActor () -> Void) {
    guard observer == nil else { return }
    status = .waiting
    self.context = context
    self.onImport = onImport
    observer = NotificationCenter.default.addObserver(
      forName: NSPersistentCloudKitContainer.eventChangedNotification, object: nil, queue: .main
    ) { [weak self] notification in
      guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
        as? NSPersistentCloudKitContainer.Event else { return }
      let isImport = event.type == .import, ended = event.endDate, succeeded = event.succeeded
      let error = event.error.map(Self.message)
      MainActor.assumeIsolated {
        guard let self else { return }
        guard let ended else {
          self.status = .syncing
          return
        }
        guard succeeded else {
          self.fail(error ?? "iCloud couldn’t sync.")
          return
        }
        self.status = .synced(ended)
        if isImport {
          if let context = self.context { StudioPersistence.resolveVersionConflicts(in: context) }
          self.imports += 1
          self.onImport()
        }
      }
    }
  }

  private func fail(_ message: String) {
    status = .failed(message)
    Task {
      // A missing account is reported as a generic Core Data error.
      guard let account = try? await CKContainer(identifier: Self.containerID).accountStatus(), account != .available,
            case .failed = status else { return }
      status = .failed(account == .noAccount ? "Sign in to iCloud in system settings to sync." : "iCloud is unavailable for this account.")
    }
  }

  private nonisolated static func message(for error: any Error) -> String {
    switch (error as? CKError)?.code {
    case .networkUnavailable, .networkFailure: "Offline. Changes sync when you reconnect."
    case .quotaExceeded: "Your iCloud storage is full."
    default: error.localizedDescription
    }
  }

  // MARK: - Labels

  var title: String {
    switch status {
    case .off: "Saved locally"
    case .waiting: "Connecting to iCloud"
    case .syncing: "Syncing with iCloud"
    case .synced: "Synced with iCloud"
    case .failed: "iCloud sync paused"
    }
  }

  var detail: String {
    switch status {
    case .off: "Drafts, flows and analytics snapshots are saved on this device."
    case .waiting, .syncing: "Drafts and flows are saved on this device and sync through iCloud."
    case .synced(let date): "Drafts and flows last synced \(date.formatted(.relative(presentation: .named)))."
    case .failed(let message): "\(message) Your changes are saved on this device."
    }
  }

  var symbolName: String {
    switch status {
    case .off: "checkmark.circle.fill"
    case .waiting, .syncing: "arrow.triangle.2.circlepath.icloud"
    case .synced: "checkmark.icloud"
    case .failed: "exclamationmark.icloud"
    }
  }

  var hasFailed: Bool {
    if case .failed = status { true } else { false }
  }

  #if DEBUG
  /// Creates the CloudKit record types in the Development environment from an empty, disposable store.
  /// Deploy them to Production in CloudKit Console afterwards.
  nonisolated static func initializeSchema() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "finetext-schema-\(UUID().uuidString).store")
    guard let model = NSManagedObjectModel.makeManagedObjectModel(for: StudioPersistence.syncedModels) else {
      throw CocoaError(.featureUnsupported)
    }
    let description = NSPersistentStoreDescription(url: url)
    description.cloudKitContainerOptions = .init(containerIdentifier: containerID)
    description.shouldAddStoreAsynchronously = false
    let container = NSPersistentCloudKitContainer(name: "Drafts", managedObjectModel: model)
    container.persistentStoreDescriptions = [description]
    var failure: (any Error)?
    container.loadPersistentStores { failure = $1 }
    if let failure { throw failure }
    try container.initializeCloudKitSchema()
  }
  #endif
}
