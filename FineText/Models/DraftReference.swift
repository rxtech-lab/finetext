import Foundation

/// A source kept with a draft. Passages link to it with ordinary Markdown links.
struct DraftReference: Codable, Identifiable, Hashable, Sendable {
  var id = UUID()
  var title = ""
  /// Empty for books, notes and other sources without a page.
  var url = ""
  var quote = ""
  var note = ""
  var addedBy = DraftChangeSource.user
  var createdAt = Date.now

  var displayTitle: String {
    if !title.trimmed.isEmpty { return title.trimmed }
    return webURL?.host ?? "Untitled reference"
  }

  var webURL: URL? { Self.webLink(url).flatMap(URL.init(string:)) }

  /// Web sources use their own address, so exported and published links keep working.
  var linkTarget: String { Self.webLink(url) ?? "\(DraftReferenceLinks.scheme):\(id.uuidString)" }

  /// Nil unless the address is a web page. Parentheses would end a Markdown link early.
  static func webLink(_ raw: String) -> String? {
    guard let url = DraftMarkdown.normalizedURL(from: raw), EvidenceClient.isWebLink(url) else { return nil }
    return url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
  }
}

/// Finds and edits the Markdown links between a draft's text and its references.
enum DraftReferenceLinks {
  /// Only used by references without a web page. It never leaves the draft.
  static let scheme = "finetext-ref"
  private static let internalTarget = scheme + #":[0-9A-Fa-f-]{36}"#

  private static func links(to target: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: #"(?<!!)\[([^\[\]\n]+)\]\((\#(target))\)"#)
  }

  private static func matches(_ target: String, in text: String) -> [NSTextCheckingResult] {
    links(to: target).matches(in: text, range: NSRange(text.startIndex..., in: text))
  }

  static func referenceID(from link: String) -> UUID? {
    guard link.hasPrefix(scheme + ":") else { return nil }
    return UUID(uuidString: String(link.dropFirst(scheme.count + 1)))
  }

  static func count(of target: String, in text: String) -> Int {
    guard text.contains("](\(target))") else { return 0 }
    return matches(NSRegularExpression.escapedPattern(for: target), in: text).count
  }

  static func removing(_ target: String, from text: String) -> String {
    guard text.contains("](\(target))") else { return text }
    return links(to: NSRegularExpression.escapedPattern(for: target))
      .stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
  }

  /// Links without a page mean nothing outside the draft. Keep only their text.
  static func removingInternal(from text: String) -> String {
    guard text.contains("](\(scheme):") else { return text }
    return links(to: internalTarget)
      .stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
  }

  /// Links the first occurrence that isn't already inside a link. Nil when the passage isn't there.
  static func linking(_ passage: String, to target: String, in text: String) -> String? {
    let passage = passage.trimmed
    guard !passage.isEmpty, !passage.contains(where: \.isNewline), !passage.contains("["), !passage.contains("]") else { return nil }
    let taken = matches(#"[^()\s]+"#, in: text).compactMap { Range($0.range, in: text) }
    var start = text.startIndex
    while let found = text.range(of: passage, range: start..<text.endIndex) {
      if !taken.contains(where: { $0.overlaps(found) }) {
        return text.replacingCharacters(in: found, with: "[\(passage)](\(target))")
      }
      start = found.upperBound
    }
    return nil
  }

  /// Flows receive text without internal links. Put them back where a passage survived.
  static func restoring(from previous: String, in text: String) -> String {
    guard previous.contains("](\(scheme):") else { return text }
    return matches(internalTarget, in: previous).reduce(text) { result, match in
      guard let label = Range(match.range(at: 1), in: previous), let target = Range(match.range(at: 2), in: previous),
            count(of: String(previous[target]), in: result) == 0 else { return result }
      return linking(String(previous[label]), to: String(previous[target]), in: result) ?? result
    }
  }
}

extension ContentDraft {
  var references: [DraftReference] {
    get { referencesData.flatMap { try? JSONDecoder().decode([DraftReference].self, from: $0) } ?? [] }
    set { referencesData = newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue) }
  }

  /// Only public citation details belong in a post. Keep quotes, notes and internal links out.
  var referenceListForPost: String? {
    let entries = references.enumerated().map { index, reference in
      let title = reference.title.trimmed
      let address = reference.webURL?.absoluteString
      let label = title.isEmpty || title == address ? nil : title
      let source = [label, address].compactMap { $0 }.joined(separator: " — ")
      return "\(index + 1). \(source.isEmpty ? reference.displayTitle : source)"
    }
    return entries.isEmpty ? nil : (["References"] + entries).joined(separator: "\n")
  }

  func linkCount(to reference: DraftReference) -> Int {
    DraftReferenceLinks.count(of: reference.linkTarget, in: originalText)
  }

  func reference(forLink target: String) -> DraftReference? {
    if let id = DraftReferenceLinks.referenceID(from: target) {
      return references.first { $0.id == id }
    }
    guard let address = DraftReference.webLink(target) else { return nil }
    return references.first { $0.linkTarget == address }
  }

  /// Adds or updates a reference. The same page is stored once, and changing its address moves its links.
  @discardableResult
  func saveReference(_ reference: DraftReference) -> DraftReference {
    var all = references
    var saved = reference
    saved.url = DraftReference.webLink(reference.url) ?? ""
    if let index = all.firstIndex(where: { $0.id == saved.id }) {
      let old = all[index].linkTarget
      all[index] = saved
      if old != saved.linkTarget {
        originalText = originalText.replacingOccurrences(of: "](\(old))", with: "](\(saved.linkTarget))")
      }
    } else if !saved.url.isEmpty, let index = all.firstIndex(where: { $0.url == saved.url }) {
      if all[index].title.isEmpty { all[index].title = saved.title }
      if all[index].quote.isEmpty { all[index].quote = saved.quote }
      if all[index].note.isEmpty { all[index].note = saved.note }
      saved = all[index]
    } else {
      all.append(saved)
    }
    references = all
    return saved
  }

  /// Linked passages stay in the draft as plain text.
  func removeReference(_ id: UUID) {
    guard let reference = references.first(where: { $0.id == id }) else { return }
    originalText = DraftReferenceLinks.removing(reference.linkTarget, from: originalText)
    references.removeAll { $0.id == id }
  }
}
