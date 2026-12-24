import Foundation

enum DraftStatisticsTests {
  static func run() {
    let mixed = DraftStatistics(markdown: "## 我的价值\n\n- 熟悉 API，还有 **Vibe Coding**。\n- See [the docs](https://example.com)!")
    precondition(mixed.text == "我的价值\n\n熟悉 API，还有 Vibe Coding。\nSee the docs!", mixed.text)
    precondition(mixed.chineseCharacters == 8)
    precondition(mixed.words == 8 + 3 + 3)
    precondition(mixed.punctuation == 3)
    precondition(mixed.characters == 4 + 22 + 13, "\(mixed.characters)")
    precondition(mixed.charactersWithoutSpaces == 39 - 3 - 2, "\(mixed.charactersWithoutSpaces)")
    precondition(mixed.charactersWithoutPunctuation == mixed.charactersWithoutSpaces - 3)
    precondition(mixed.paragraphs == 3)

    let empty = DraftStatistics(markdown: "")
    precondition(empty.characters == 0 && empty.words == 0 && empty.paragraphs == 0)
    print("PASS: draft statistics for Chinese, mixed text, lists and links")
  }
}
