import SwiftUI

struct WritingEvidenceRow: View {
  let ref: VerifiedClaimPayload

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Label(ref.status.displayName, systemImage: ref.status.symbolName)
          .foregroundStyle(ref.status.isWarning ? Color.orange : .green)
        if let url = URL(string: ref.sourceURL), EvidenceClient.isWebLink(url) {
          Link(ref.sourceTitle.isEmpty ? url.absoluteString : ref.sourceTitle, destination: url).lineLimit(1)
        }
      }
      Text(ref.claimText).fontWeight(.medium)
      Text(ref.summary)
      if !ref.supportingPassage.isEmpty { Text("“\(ref.supportingPassage)”").foregroundStyle(.secondary) }
    }.padding(.vertical, 5).textSelection(.enabled)
  }
}
