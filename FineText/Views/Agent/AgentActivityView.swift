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
  @State private var position = ScrollPosition(edge: .bottom)
  @State private var following = true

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
          ScrollView {
            VStack(alignment: .leading, spacing: 14) {
              ForEach(entries) { entry in
                row(entry)
              }
            }
            .padding(20)
          }
          .scrollPosition($position)
          .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
            ScrollMetrics(offset: geometry.visibleRect.minY,
                          bottom: geometry.visibleRect.maxY,
                          height: geometry.contentSize.height)
          } action: { old, new in
            if new.bottom >= new.height - 1 {
              following = true
            } else if new.offset < old.offset {
              following = false
            } else if following && new.height > old.height {
              position.scrollTo(edge: .bottom)
            }
          }
          .overlay(alignment: .bottom) {
            if !following {
              Button {
                following = true
                position.scrollTo(edge: .bottom)
              } label: {
                Label("Jump to latest", systemImage: "arrow.down")
              }
              .buttonStyle(.glass)
              .padding(.bottom, 12)
            }
          }
        }
      }
      .navigationTitle(title)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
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

  private struct ScrollMetrics: Equatable {
    let offset, bottom, height: CGFloat
  }

  @ViewBuilder private func row(_ entry: AgentActivity.Entry) -> some View {
    switch entry.kind {
    case let .tool(tool, attempt, state):
      toolCard(entry, tool: tool, attempt: attempt, state: state)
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
          }
          .padding(.top, 6)
        } else {
          Text(verbatim: entry.text)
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

  private func toolCard(_ entry: AgentActivity.Entry, tool: AgentActivity.Tool, attempt: Int,
                        state: AgentActivity.ToolState) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Image(systemName: tool == .scriptAndScore ? "text.badge.star" : "film.stack")
          .font(.title3)
          .foregroundStyle(.tint)
          .frame(width: 36, height: 36)
          .background(.tint.opacity(0.1), in: .rect(cornerRadius: 9))
        VStack(alignment: .leading, spacing: 3) {
          HStack {
            Text(tool == .scriptAndScore ? "Script and score" : "Motion design")
              .fontWeight(.semibold)
            if attempt > 1 {
              Text("Attempt \(attempt)").foregroundStyle(.secondary)
            }
          }
          HStack(spacing: 6) {
            if !entry.title.isEmpty {
              Text(verbatim: entry.title).lineLimit(1).truncationMode(.middle)
              Text("·")
            }
            Text(entry.date, style: .time)
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        Spacer()
        Group {
          switch state {
          case .running:
            HStack {
              ProgressView().controlSize(.small)
              Text("Running")
            }
          case .completed:
            Label("Completed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
          case .retried:
            Label("Retried", systemImage: "arrow.clockwise").foregroundStyle(.orange)
          case .failed:
            Label("Failed", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
          case .cancelled:
            Label("Cancelled", systemImage: "stop.circle").foregroundStyle(.secondary)
          }
        }
        .font(.callout.weight(.medium))
        .labelStyle(.titleAndIcon)
        .fixedSize()
      }
      if let notes = entry.productionNotes,
         [notes.concept, notes.voice, notes.music].contains(where: { $0?.trimmed.isEmpty == false }) {
        DisclosureGroup("Production notes") {
          VStack(alignment: .leading, spacing: 12) {
            planSection("Concept", symbol: "film", text: notes.concept)
            planSection("Voice", symbol: "waveform", text: notes.voice)
            planSection("Music", symbol: "music.note", text: notes.music)
          }
          .padding(.top, 8)
        }
        .font(.callout)
      }
    }
    .padding(14)
    .background(.background.secondary, in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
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
