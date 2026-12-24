import Foundation
import SwiftData

/// One saved assistant conversation.
@Model final class AgentChatSession {
  var id = UUID()
  var title = ""
  var preview = ""
  var createdAt = Date.now
  var updatedAt = Date.now
  @Attribute(.externalStorage) var transcript = Data()

  init(id: UUID = UUID()) { self.id = id }
}
