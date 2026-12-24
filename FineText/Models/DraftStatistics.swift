import Foundation

/// Counts what a reader sees. List markers, link addresses, media and line breaks are left out.
struct DraftStatistics {
  let text: String

  init(markdown: String) {
    text = DraftMarkdown.parseMarkdown(markdown).map { $0.runs.map(\.text).joined() }.joined(separator: "\n")
  }

  var characters: Int { text.count { !$0.isNewline } }
  var charactersWithoutSpaces: Int { text.count { !$0.isWhitespace } }
  var punctuation: Int { text.count(where: \.isPunctuation) }
  var charactersWithoutPunctuation: Int { charactersWithoutSpaces - punctuation }
  var chineseCharacters: Int { text.count(where: Self.isChinese) }
  var paragraphs: Int { text.split(whereSeparator: \.isNewline).count { !$0.allSatisfy(\.isWhitespace) } }

  /// Each Chinese character is a word, as in Word and WPS. Other scripts use the system's word breaks.
  var words: Int {
    let other = String(text.map { Self.isChinese($0) ? " " : $0 })
    var count = chineseCharacters
    other.enumerateSubstrings(in: other.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in count += 1 }
    return count
  }

  private static func isChinese(_ character: Character) -> Bool {
    character.unicodeScalars.first?.properties.isIdeographic == true
  }
}

extension ContentDraft {
  var statistics: DraftStatistics { DraftStatistics(markdown: textMarkdown) }
}
