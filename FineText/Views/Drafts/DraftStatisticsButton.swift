import SwiftUI

/// Floats over the text. The full counts are only worked out while the popover is open.
struct DraftStatisticsButton: View {
  let draft: ContentDraft
  @State private var showing = false

  var body: some View {
    Button { showing.toggle() } label: {
      Text(LocalizableKey.characterCount.format(draft.statistics.characters))
        .font(.callout.monospacedDigit())
    }
    .buttonStyle(.glass)
    .buttonBorderShape(.capsule)
    .controlSize(.large)
    .help(LocalizableKey.textStatistics.string)
    .popover(isPresented: $showing, arrowEdge: .top) { DraftStatisticsView(statistics: draft.statistics) }
  }
}

struct DraftStatisticsView: View {
  let statistics: DraftStatistics

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(LocalizableKey.textStatistics.string).font(.headline)
      row(.statisticsWords, statistics.words)
        .help(LocalizableKey.statisticsWordsHint.string)
      row(.statisticsChinese, statistics.chineseCharacters)
      row(.statisticsParagraphs, statistics.paragraphs)
      Divider()
      row(.statisticsCharacters, statistics.characters)
      row(.statisticsWithoutSpaces, statistics.charactersWithoutSpaces)
      row(.statisticsWithoutPunctuation, statistics.charactersWithoutPunctuation)
      row(.statisticsPunctuation, statistics.punctuation)
    }
    .padding(16)
    .frame(width: 290)
  }

  private func row(_ title: LocalizableKey, _ value: Int) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(title.string).foregroundStyle(.secondary)
      Spacer(minLength: 16)
      Text(value, format: .number).monospacedDigit().fontWeight(.medium)
    }
    .accessibilityElement(children: .combine)
  }
}
