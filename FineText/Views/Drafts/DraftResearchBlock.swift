import SwiftUI

struct DraftResearchBlock: View {
  nonisolated static let height: CGFloat = 146
  let job: DraftResearchJob
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      VStack(alignment: .leading, spacing: 8) {
        Text(job.rounds.last?.instruction ?? "").font(.headline).lineLimit(1)
        let text = job.rounds.last?.text ?? ""
        if text.isEmpty {
          Text(job.status + "…").foregroundStyle(.secondary)
        } else {
          Text(verbatim: String(text.suffix(340)))
            .font(.system(size: 15)).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: .infinity, alignment: .bottomLeading)
            .clipped()
        }
        Spacer(minLength: 0)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .padding(.horizontal, 15).padding(.bottom, 14).padding(.top, 46)
      .background(Color.accentColor.opacity(0.035))
      .overlay(alignment: .top) {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Researching").fontWeight(.semibold)
          if !job.sources.isEmpty {
            Text("· \(job.sources.count) sources").foregroundStyle(.secondary)
          }
          Spacer()
          Label("Live activity", systemImage: "bubble.left.and.bubble.right")
          Image(systemName: "chevron.right").font(.caption)
        }
        .font(.callout).foregroundStyle(.tint)
        .padding(.horizontal, 15).frame(height: 36)
        .background(Color.accentColor.opacity(0.07))
      }
      .clipShape(.rect(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.tint.opacity(0.45)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("View live activity and steer research")
  }
}
