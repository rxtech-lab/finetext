import Foundation
import SwiftData

/// The bytes of an image in a draft, so iCloud can carry it to other devices.
/// Each device still reads its own copy in the media folder and restores a missing one from here.
@Model final class DraftImage {
  /// The ID in the draft's Markdown.
  var id = UUID()
  var draftID = UUID()
  @Attribute(.externalStorage) var data: Data?

  init(id: UUID, draftID: UUID, data: Data) {
    self.id = id
    self.draftID = draftID
    self.data = data
  }
}

extension ContentDraft {
  func storedImages(in context: ModelContext) -> [DraftImage] {
    let id = self.id
    return (try? context.fetch(FetchDescriptor<DraftImage>(predicate: #Predicate { $0.draftID == id }))) ?? []
  }

  func deleteStoredImages(in context: ModelContext) {
    for image in storedImages(in: context) { context.delete(image) }
  }
}
