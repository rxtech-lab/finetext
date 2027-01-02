import RxAgentSDK
import SwiftUI

struct DraftResearchPrompt: View {
  @Environment(StudioController.self) private var studio
  let editingSelection: Bool
  let send: (String, ModelRef?) -> Void
  @State private var question = ""
  @State private var model: ModelRef?
  @FocusState private var focused: Bool
  @Environment(\.dismiss) private var dismiss

  private var demo: Bool { FineTextSession.current == .demo }
  private var available: Bool {
    guard !demo else { return true }
    guard let agent = model ?? studio.preferences.agent(for: .flowStep) else { return false }
    return studio.evidence.searchAvailable() && studio.workspace.providers.isAvailable(agent)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label(editingSelection ? "Research and edit selection" : "Research", systemImage: "globe")
        .font(.headline)
      HStack(spacing: 10) {
        TextField("What would you like to research?", text: $question)
          .textFieldStyle(.plain).font(.body)
          .focused($focused).onSubmit(submit)
          .onExitCommand { dismiss() }
        Button("Send", systemImage: "arrow.up.circle.fill", action: submit)
          .labelStyle(.iconOnly).buttonStyle(.plain).font(.title2).foregroundStyle(.tint)
          .disabled(!available || question.trimmed.isEmpty)
      }
      .padding(10)
      .background(.background, in: .rect(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.tint.opacity(0.5)))
      if demo {
        Text("Demo session · Sample sources and response").font(.caption).foregroundStyle(.secondary)
      } else {
        StepModelPicker(kind: .text, purpose: .rewrite, selected: model, inline: true,
                        defaultTitle: "Last rewrite model") { model = $0 }
        Text(!studio.evidence.searchAvailable() ? "Sign in to Flowcy to search the web." :
              !available ? "Choose an available writing model." :
              editingSelection ? "Flowcy searches with your question and selected text." : "Web search by Flowcy")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .padding(16).frame(width: 374)
    .onAppear { focused = true }
  }

  private func submit() {
    guard available, !question.trimmed.isEmpty else { return }
    send(question.trimmed, model ?? studio.preferences.agent(for: .flowStep))
  }
}

struct DraftResearchActivity: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let job: DraftResearchJob
  @State private var session: DraftResearchSession?

  var body: some View {
    VStack(spacing: 0) {
      ZStack(alignment: .trailing) {
        Text("Research activity")
          .font(.headline)
          .accessibilityAddTraits(.isHeader)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button("Done") { dismiss() }
          .buttonStyle(.glass)
          .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 20)
      .frame(height: 52)
      Divider()
      Group {
        if let session {
          conversation(session)
        } else {
          status
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(minWidth: 520, idealWidth: 620, maxWidth: .infinity, minHeight: 460, idealHeight: 620, maxHeight: .infinity)
    .onAppear { session = studio.researchSessions.first { $0.job === job } }
  }

  @ViewBuilder private func conversation(_ session: DraftResearchSession) -> some View {
    @Bindable var session = session
    let agent = session.agent
    if job.running {
      AgentChatView(agent: agent, draft: $session.draft) {
        status
      }
      .agentToolbar(.hidden)
      .onChange(of: agent.queuedTurns.first?.id, initial: true) { _, turn in
        // A research follow-up redirects the current answer immediately.
        if let turn { agent.sendQueuedTurnNow(id: turn) }
      }
    } else {
      VStack(spacing: 0) {
        AgentTranscriptList(items: AgentTranscriptItem.items(for: agent.thread.messages),
                            accessoryContent: { _ in EmptyView() },
                            rowContent: { AgentMessageRow(item: $0) })
        status.padding(16)
      }
    }
  }

  private var status: some View {
    HStack(spacing: 10) {
      Label(job.status, systemImage: "globe")
        .foregroundStyle(.secondary)
      if !job.sources.isEmpty {
        Menu("\(job.sources.count) sources") {
          ForEach(job.sources, id: \.url) { source in
            Link(source.title, destination: source.url)
          }
        }
        .fixedSize().menuStyle(.borderlessButton)
      }
    }
    .font(.callout)
  }
}
