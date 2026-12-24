import Foundation

/// A readable diff for prose: paragraphs are matched first, then words inside the changed ones.
struct TextDiff: Sendable {
  enum Kind: Sendable { case same, removed, added }

  struct Span: Hashable, Sendable {
    let kind: Kind
    var text: String
  }

  struct Row: Identifiable, Sendable {
    enum Content: Sendable {
      case text([Span])
      /// Unchanged paragraphs left out.
      case gap(Int)
    }
    let id: Int
    let content: Content
    var isChanged: Bool {
      if case .text(let spans) = content { return spans.contains { $0.kind != .same } }
      return false
    }
  }

  let rows: [Row]
  let addedWords: Int
  let removedWords: Int

  /// `context` is the number of unchanged paragraphs kept around each change.
  init(from old: String, to new: String, context: Int = 1) {
    var lines: [[Span]] = []
    let before = Self.paragraphs(old), after = Self.paragraphs(new)
    Self.walk(before, after) { removed, added in
      if removed.isEmpty && added.isEmpty { return }
      for index in 0..<max(removed.count, added.count) {
        let from = index < removed.count ? removed[index] : nil
        let to = index < added.count ? added[index] : nil
        if let from, let to, let merged = Self.words(from, to) {
          lines.append(merged)
        } else {
          if let from { lines.append([Span(kind: .removed, text: from)]) }
          if let to { lines.append([Span(kind: .added, text: to)]) }
        }
      }
    } same: { lines.append([Span(kind: .same, text: $0)]) }

    let changed = lines.indices.filter { lines[$0].contains { $0.kind != .same } }
    var rows: [Row] = []
    var hidden = 0
    for index in lines.indices {
      if changed.contains(where: { abs($0 - index) <= context }) {
        if hidden > 0 { rows.append(Row(id: rows.count, content: .gap(hidden))); hidden = 0 }
        rows.append(Row(id: rows.count, content: .text(lines[index])))
      } else {
        hidden += 1
      }
    }
    if hidden > 0, !rows.isEmpty { rows.append(Row(id: rows.count, content: .gap(hidden))) }
    self.rows = rows
    func count(_ kind: Kind) -> Int {
      lines.joined().filter { $0.kind == kind }.reduce(0) { $0 + RewriteWordLimit.count($1.text) }
    }
    addedWords = count(.added)
    removedWords = count(.removed)
  }

  private static func paragraphs(_ text: String) -> [String] {
    DraftImageReference.mediaPattern.stringByReplacingMatches(
      in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "[$1]"
    ).components(separatedBy: .newlines).filter { !$0.trimmed.isEmpty }
  }

  /// Visits both sequences in order, one run of changes or one shared element at a time.
  private static func walk<Element: Hashable>(_ old: [Element], _ new: [Element],
                                              changed: ([Element], [Element]) -> Void, same: (Element) -> Void) {
    var removed = Set<Int>(), added = Set<Int>()
    for change in new.difference(from: old) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): added.insert(offset)
      }
    }
    var i = 0, j = 0
    while i < old.count || j < new.count {
      let from = i, to = j
      while removed.contains(i) { i += 1 }
      while added.contains(j) { j += 1 }
      changed(Array(old[from..<i]), Array(new[to..<j]))
      if i < old.count && j < new.count {
        same(old[i])
        i += 1
        j += 1
      }
    }
  }

  /// Nil when the paragraphs share too little to read as one edited paragraph.
  private static func words(_ old: String, _ new: String) -> [Span]? {
    let before = tokens(old), after = tokens(new)
    guard before.count <= 2000, after.count <= 2000 else { return nil }
    var spans: [Span] = []
    var removed = "", added = "", space = ""
    var shared = 0
    func flush() {
      if !removed.isEmpty { spans.append(Span(kind: .removed, text: removed)) }
      if !added.isEmpty { spans.append(Span(kind: .added, text: added)) }
      if !space.isEmpty { keep(space) }
      (removed, added, space) = ("", "", "")
    }
    func keep(_ text: String) {
      if spans.last?.kind == .same { spans[spans.count - 1].text += text } else { spans.append(Span(kind: .same, text: text)) }
    }
    walk(before, after) { from, to in
      guard !from.isEmpty || !to.isEmpty else { return }
      // A lone space between two changed words belongs to the change.
      if !space.isEmpty { removed += space; added += space; space = "" }
      removed += from.joined()
      added += to.joined()
    } same: { token in
      if token.allSatisfy(\.isWhitespace), !removed.isEmpty || !added.isEmpty {
        space += token
      } else {
        flush()
        keep(token)
        shared += token.count
      }
    }
    flush()
    return shared * 3 >= min(old.count, new.count) ? spans : nil
  }

  /// Words stay whole. Scripts written without spaces are compared by character.
  private static func tokens(_ text: String) -> [String] {
    var result: [String] = []
    var word = ""
    for character in text {
      let ideographic = character.unicodeScalars.first.map { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) } ?? false
      if (character.isLetter || character.isNumber || character == "'" || character == "’") && !ideographic {
        word.append(character)
      } else {
        if !word.isEmpty { result.append(word); word = "" }
        result.append(String(character))
      }
    }
    if !word.isEmpty { result.append(word) }
    return result
  }
}
