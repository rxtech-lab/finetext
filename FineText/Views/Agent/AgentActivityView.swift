import SwiftUI

extension AgentActivity.Key: Identifiable {
  var id: Self { self }
}

/// Live view of what a flow step asks its model or agent, and what comes back.
/// Video steps show the same chat next to their preview, in `VideoAgentWindowView`.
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
          AgentCardList {
            ForEach(entries) { AgentEntryCard(entry: $0) }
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
}
