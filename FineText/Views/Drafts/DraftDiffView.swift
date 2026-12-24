import SwiftUI

/// Changed paragraphs with removed and added words marked in place.
struct DraftDiffView: View {
  let diff: TextDiff
  var limit: Int?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(limit.map { Array(diff.rows.prefix($0)) } ?? diff.rows) { row in
        switch row.content {
        case .gap(let count):
          Text("\(count) unchanged paragraph\(count == 1 ? "" : "s")")
            .font(.caption)
            .foregroundStyle(.tertiary)
            .padding(.leading, 11)
        case .text(let spans):
          HStack(alignment: .top, spacing: 8) {
            Capsule().fill(row.isChanged ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear)).frame(width: 3)
            Text(styled(spans))
              .foregroundStyle(row.isChanged ? .primary : .secondary)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(spoken(spans))
        }
      }
      if diff.rows.isEmpty {
        Text("No text changes").foregroundStyle(.secondary)
      }
    }
    .font(.callout)
  }

  private func styled(_ spans: [TextDiff.Span]) -> AttributedString {
    spans.reduce(into: AttributedString()) { result, span in
      var part = AttributedString(span.text)
      switch span.kind {
      case .same: break
      case .added:
        part.backgroundColor = .green.opacity(0.22)
      case .removed:
        part.backgroundColor = .red.opacity(0.16)
        part.strikethroughStyle = .single
        part.foregroundColor = .secondary
      }
      result += part
    }
  }

  private func spoken(_ spans: [TextDiff.Span]) -> String {
    spans.map { span in
      switch span.kind {
      case .same: span.text
      case .added: "added: \(span.text)"
      case .removed: "removed: \(span.text)"
      }
    }.joined(separator: " ")
  }
}

struct DraftDiffCounts: View {
  let diff: TextDiff

  var body: some View {
    HStack(spacing: 6) {
      Text("+\(diff.addedWords)").foregroundStyle(.green)
      Text("−\(diff.removedWords)").foregroundStyle(.red)
    }
    .font(.caption.monospacedDigit().weight(.semibold))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(diff.addedWords) words added, \(diff.removedWords) removed")
  }
}
