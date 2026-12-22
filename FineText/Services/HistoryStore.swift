import Foundation
import SwiftData

enum HistoryStore {
  static let pageSize = 20

  /// Keep MCP jobs separate from the draft currently being edited in the menu.
  @MainActor static func createRewriteSession(in context: ModelContext, text: String, item: RewriteItem) throws -> RefinementSession {
    let session = RefinementSession()
    session.originalText = text
    context.insert(session)
    session.rewrites.append(item)
    try context.save()
    return session
  }

  @MainActor static func page(in context: ModelContext, query: String, offset: Int) throws -> [RefinementSession] {
    var descriptor = descriptor(query: query, limit: pageSize)
    descriptor.fetchOffset = offset
    return try context.fetch(descriptor)
  }

  /// The menu bar and the live desktop query use the same search fields and ordering.
  static func descriptor(query: String, limit: Int) -> FetchDescriptor<RefinementSession> {
    let nonempty = #Predicate<RefinementSession> {
      !$0.originalText.isEmpty || !$0.rewrites.isEmpty || !$0.translations.isEmpty || !$0.images.isEmpty
    }
    let original = #Predicate<RefinementSession> { $0.originalText.localizedStandardContains(query) }
    let title = #Predicate<RefinementSession> { $0.summaryTitle.localizedStandardContains(query) }
    let rewrites = #Predicate<RefinementSession> { $0.rewrites.contains { $0.output.localizedStandardContains(query) } }
    let translations = #Predicate<RefinementSession> { $0.translations.contains { $0.output.localizedStandardContains(query) } }
    let images = #Predicate<RefinementSession> { $0.images.contains { $0.instruction.localizedStandardContains(query) } }
    let matches = #Predicate<RefinementSession> {
      original.evaluate($0) || title.evaluate($0) || rewrites.evaluate($0) || translations.evaluate($0) || images.evaluate($0)
    }
    let predicate = query.isEmpty ? nonempty : #Predicate<RefinementSession> {
      nonempty.evaluate($0) && matches.evaluate($0)
    }
    var descriptor = FetchDescriptor<RefinementSession>(predicate: predicate, sortBy: [
      SortDescriptor(\.updatedAt, order: .reverse), SortDescriptor(\.createdAt, order: .reverse)
    ])
    descriptor.fetchLimit = limit
    return descriptor
  }
}
