import SwiftUI

extension AgentActivity.Key: Identifiable {
  var id: Self { self }
}

/// Live view of what a flow step asks its model or agent, and what comes back.
struct AgentActivityView: View {
  @Environment(\.dismiss) private var dismiss
  let key: AgentActivity.Key
  let title: String
  private var activity: AgentActivity { .shared }

  var body: some View {
    let entries = activity.entries(for: key)
    let live = activity.isLive(key)
    NavigationStack {
      Group {
        if entries.isEmpty {
          ContentUnavailableView(live ? "Waiting for the Agent" : "No Agent Chat",
            systemImage: "bubble.left.and.text.bubble.right",
            description: Text(live ? "Messages appear here as soon as the step sends its first request."
                                   : "Run this step to see its conversation. Chats are kept while FineText is open."))
        } else {
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(entries) { entry in
                  row(entry).id(entry.id)
                }
                Color.clear.frame(height: 1).id("end")
              }
              .padding(20)
            }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: entries.last?.text.count) {
              if live { proxy.scrollTo("end", anchor: .bottom) }
            }
          }
        }
      }
      .navigationTitle(title)
      .toolbar {
        ToolbarItem(placement: .status) {
          if live {
            Label("Live", systemImage: "dot.radiowaves.left.and.right")
              .labelStyle(.titleAndIcon)
              .foregroundStyle(.green)
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .frame(minWidth: 640, idealWidth: 760, maxWidth: .infinity, minHeight: 640, idealHeight: 820, maxHeight: .infinity)
  }

  @ViewBuilder private func row(_ entry: AgentActivity.Entry) -> some View {
    switch entry.kind {
    case .request:
      VStack(alignment: .leading, spacing: 6) {
        Label(entry.title, systemImage: "arrow.up.circle.fill")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.tint)
        DisclosureGroup("Prompt") {
          Text(entry.text)
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
        .font(.callout)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    case .reply:
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 6) {
          Label(entry.title, systemImage: "sparkles")
            .font(.subheadline.weight(.semibold))
          if entry.streaming { ProgressView().controlSize(.small) }
          Spacer()
          Text(entry.date, style: .time)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if entry.text.isEmpty {
          Text("Thinking…").foregroundStyle(.secondary)
        } else if let plan = entry.productionPlan {
          VStack(alignment: .leading, spacing: 14) {
            planSection("Concept", symbol: "film", text: plan.concept)
            planSection("Narration", symbol: "mic", text: plan.narration)
            planSection("Voice", symbol: "waveform", text: plan.voice)
            planSection("Music", symbol: "music.note", text: plan.music)
            DisclosureGroup("Raw response") {
              Text(verbatim: entry.text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
          }
          .padding(.top, 6)
        } else {
          // Long code replies stream for minutes. Show the newest part until the reply is complete.
          Text(entry.streaming && entry.text.count > 4000 ? "…" + entry.text.suffix(4000) : entry.text)
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    case .status:
      Label(entry.text, systemImage: "film")
        .font(.callout)
        .foregroundStyle(.secondary)
    case .problem:
      Label {
        Text("Sent back to fix: \(entry.text)")
      } icon: {
        Image(systemName: "exclamationmark.triangle.fill")
      }
      .font(.callout)
      .foregroundStyle(.orange)
    }
  }

  @ViewBuilder private func planSection(_ title: LocalizedStringKey, symbol: String, text: String?) -> some View {
    if let text = text?.trimmed, !text.isEmpty {
      VStack(alignment: .leading, spacing: 5) {
        Label(title, systemImage: symbol)
          .font(.headline)
          .labelStyle(.titleAndIcon)
        Text(verbatim: text)
          .font(.body)
          .lineSpacing(4)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}
