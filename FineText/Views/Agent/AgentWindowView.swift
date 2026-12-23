import AppKit
import RxAgentSDK
import SwiftUI

/// Dedicated macOS Agent Chat window modeled after FlowcyDraw's AgentPanel,
/// powered by `RxAgentSDK` with full support for FineText tools, JSON-rendered UI,
/// interactive questions, confirmed publishing, adding accounts, all coding agents,
/// and the user's Flowcy subscription.
struct AgentWindowView: View {
  @Environment(StudioController.self) private var studio
  @Environment(ProviderStore.self) private var providers
  @Bindable var chat: StudioAgentChat

  @State private var picker = false
  @State private var confirmClear = false
  @State private var discoverClients = false
  @State private var viewport: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let latestID = "agent-latest"
  private static let streamingID = "agent-streaming"
  private static let transcriptPadding: CGFloat = 16

  /// A video's chat continues its Create chat, so it uses the same cards and the app's accent.
  private var accent: Color { chat.video == nil ? agentAccent : .accentColor }
  private var created: [AgentActivity.Entry] {
    chat.video.map { AgentActivity.shared.entries(for: $0.target.activityKey) } ?? []
  }
  private var creating: Bool {
    chat.video.map { AgentActivity.shared.isLive($0.target.activityKey) } ?? false
  }

  private var theme: AgentTheme {
    var t = AgentTheme.compact
    t.accent = accent
    t.userBubble = accent
    t.userText = .white
    t.assistantText = .primary
    t.secondaryText = .secondary
    t.markdown.bodyColor = .primary
    t.toolChrome = .primary.opacity(0.035)
    t.toolBorder = .primary.opacity(0.13)
    t.cornerRadius = 14
    t.composerLines = 2...6
    return t
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider().opacity(0.6)
      if creating && created.isEmpty {
        ContentUnavailableView("Waiting for the Agent", systemImage: "bubble.left.and.text.bubble.right",
          description: Text("Messages appear here as soon as the step sends its first request."))
      } else if chat.messages.isEmpty && created.isEmpty && !chat.busy && chat.pendingQuestion == nil {
        emptyState
      } else if chat.video != nil {
        cards
      } else {
        transcript
      }
      if creating || (chat.video != nil && chat.video?.asset == nil) {
        waiting
      } else {
        footer
      }
    }
    .tint(accent)
    .agentTheme(theme)
    .frame(minWidth: 440, minHeight: 540)
    .overlay(alignment: .bottom) {
      if let overlay = studio.actionOverlay {
        ActionStatusOverlayView(overlay: overlay)
          .padding(.bottom, 86)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.snappy(duration: 0.22), value: studio.actionOverlay?.id)
    .animation(.snappy, value: chat.busy)
    .animation(.snappy, value: chat.pendingQuestion?.id)
    .onChange(of: picker, initial: true) { _, open in
      if open { discoverClients = true }
    }
    .onChange(of: chat.videoModel) { chat.useVideoModel() }
    .task(id: discoverClients || chat.source == .local ? chat.local.configuration : nil) {
      if discoverClients || chat.source == .local {
        await chat.local.prepare()
      }
    }
    .task {
      if chat.source == .flowcy || providers.flowcy.isSignedIn {
        await chat.refreshFlowcy()
      }
    }
    .confirmationDialog("Start a new chat?", isPresented: $confirmClear) {
      Button("Clear Chat", role: .destructive) { chat.clear() }
    } message: {
      Text("Your drafts, flows, and connected accounts stay intact.")
    }
    .sheet(item: $chat.sheet) { sheet in
      switch sheet {
      case .agents:
        AgentClientSettingsView(manager: FineTextAgents.manager, embedded: false)
          .frame(minWidth: 660, idealWidth: 740, maxWidth: .infinity, minHeight: 520, idealHeight: 604, maxHeight: .infinity)
      case .flowcy:
        AgentFlowcySubscriptionSheet(chat: chat)
      }
    }
    .sheet(item: $chat.presentedDialogUI) { card in
      AgentUIDialogSheet(card: card)
    }
    .sheet(
      item: $chat.pendingPublish,
      onDismiss: { chat.cancelPublish() }
    ) { prompt in
      PublishConfirmationSheet(
        compositions: prompt.compositions,
        accounts: studio.accounts,
        mediaAssets: studio.mediaAssets,
        publishingService: studio.publishingService,
        initialChoices: prompt.initialChoices
      ) { eligible in
        chat.confirmPublish(eligible)
      }
    }
    .sheet(
      item: $chat.pendingAddAccount,
      onDismiss: { chat.cancelAddAccount() }
    ) { prompt in
      ConnectAccountSheet(
        initialPlatform: prompt.initialPlatform,
        initialAlias: prompt.initialAlias
      ) { result, alias in
        chat.completeAddAccount(result: result, alias: alias)
      }
    }
    .alert(
      "Agent",
      isPresented: Binding(get: { chat.error != nil }, set: { if !$0 { chat.error = nil } })
    ) {
      Button("OK", role: .cancel) {}
    } message: {
      Text(chat.error ?? "")
    }
  }

  // MARK: - Header

  private var statusColor: Color {
    if creating { return .green }
    if chat.busy { return accent }
    return chat.notice == nil ? .green : .orange
  }

  private var header: some View {
    HStack(spacing: 10) {
      if chat.video == nil { FineTextAgentBadge(size: 30) }
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 6) {
          Text(chat.video == nil ? "FineText Agent" : "Agent Chat").font(.headline)
          if FineTextSession.current != .normal {
            Text("Demo")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(.quaternary, in: Capsule())
          }
        }
        HStack(spacing: 5) {
          Circle().fill(statusColor).frame(width: 6, height: 6)
          Text(creating ? "Creating the video…" : chat.busy ? "Working…" : chat.modelName)
            .lineLimit(1)
            .truncationMode(.middle)
            .contentTransition(.opacity)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      HStack(spacing: 2) {
        if !chat.messages.isEmpty {
          AgentHeaderIconButton("New chat", systemImage: "square.and.pencil") {
            confirmClear = true
          }
        }
        AgentHeaderIconButton("Manage Coding Agents", systemImage: "gearshape") {
          chat.sheet = .agents
        }
        AgentHeaderIconButton("Flowcy subscription & usage", systemImage: "person.crop.circle") {
          chat.sheet = .flowcy
        }
      }
      .disabled(chat.busy)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  // MARK: - Empty State

  private var emptyState: some View {
    ScrollView {
      VStack(spacing: 20) {
        VStack(spacing: 8) {
          if chat.video == nil { FineTextAgentBadge(size: 48).padding(.bottom, 4) }
          Text(chat.video == nil ? "What would you like to work on?" : "What would you like to change?")
            .font(.title3.bold())
          Text(chat.video == nil
               ? "Create or edit drafts and flows, connect accounts, publish with confirmation, or inspect visual summaries."
               : "Describe changes to the motion, pacing, colours, voice or music. The agent renders a new version when it’s done.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: 320)
        }
        .multilineTextAlignment(.center)

        VStack(alignment: .leading, spacing: 6) {
          Text("Try an example")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
          ForEach(chat.video == nil ? AgentPromptSuggestion.featured : AgentPromptSuggestion.video) { suggestion in
            Button {
              chat.draft = suggestion.prompt
            } label: {
              AgentSuggestionRow(suggestion: suggestion)
            }
            .buttonStyle(.plain)
          }
        }
        .frame(maxWidth: 400)
      }
      .padding(20)
      .frame(maxWidth: .infinity)
    }
    .defaultScrollAnchor(.center, for: .alignment)
  }

  // MARK: - Transcript

  /// The step's Create chat, then every change made since.
  private var cards: some View {
    AgentCardList(latest: lastPromptID) {
      ForEach(created) { AgentEntryCard(entry: $0) }
      ForEach(chat.messages) { AgentMessageCards(message: $0, model: chat.modelName) }
      if chat.busy, let live = chat.streamingMessage {
        AgentMessageCards(message: live, model: chat.modelName, running: true)
      }
    }
  }

  private var waiting: some View {
    Label(creating ? "You can ask for changes when the video is ready." : "Run this step to finish its video, then ask for changes.",
          systemImage: creating ? "clock" : "arrow.clockwise")
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity)
      .padding(14)
      .background(.bar)
  }

  private var lastPromptID: UUID? {
    chat.messages.last { $0.role == .user }?.id
  }

  @ViewBuilder
  private func messageRow(_ message: AgentMessage, cards: [AgentUICard]) -> some View {
    if message.role == .user {
      AgentMessageRow(item: .message(message))
    } else {
      FineTextAssistantRow {
        if !message.blocks.isEmpty {
          AgentMessageRow(item: .message(message))
        }
        ForEach(cards) { card in
          AgentUICardView(card: card) { selected in
            chat.presentedDialogUI = selected
          }
        }
      }
    }
  }

  private var transcript: some View {
    let split = chat.messages.lastIndex { $0.role == .user } ?? chat.messages.endIndex
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          ForEach(chat.messages[..<split]) { msg in
            messageRow(msg, cards: chat.uiCardsByMessageID[msg.id] ?? [])
          }

          VStack(alignment: .leading, spacing: 16) {
            ForEach(chat.messages[split...]) { msg in
              messageRow(msg, cards: chat.uiCardsByMessageID[msg.id] ?? [])
            }

            if chat.busy {
              FineTextAssistantRow {
                if let live = chat.streamingMessage, !live.blocks.isEmpty {
                  AgentMessageRow(item: .message(live))
                }
                ForEach(chat.pendingUICards) { card in
                  AgentUICardView(card: card) { selected in
                    chat.presentedDialogUI = selected
                  }
                }
                if chat.pendingQuestion == nil {
                  AgentStreamingIndicator(isStreaming: true)
                }
              }
              .id(Self.streamingID)
              .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
          }
          .frame(minHeight: max(0, viewport - Self.transcriptPadding * 2), alignment: .top)
          .id(Self.latestID)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, Self.transcriptPadding)
      }
      .scrollDismissesKeyboard(.interactively)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
      .onChange(of: lastPromptID, initial: true) { old, id in
        guard id != nil else { return }
        if old == nil || reduceMotion {
          proxy.scrollTo(Self.latestID, anchor: .top)
        } else {
          Task { @MainActor in
            withAnimation(.snappy) { proxy.scrollTo(Self.latestID, anchor: .top) }
          }
        }
      }
    }
  }

  // MARK: - Footer & Composer

  private var footer: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let prompt = chat.pendingQuestion {
        Divider().opacity(0.6)
        ScrollView {
          AgentQuestionCardView(
            prompt: prompt,
            onSubmit: { chat.answerQuestion($0) },
            onCancel: { chat.cancelQuestion() }
          )
          .padding(.horizontal, 14)
          .padding(.vertical, 6)
        }
        .frame(maxHeight: 340)
        .fixedSize(horizontal: false, vertical: true)
        .transition(.move(edge: .bottom).combined(with: .opacity))
      }

      if let notice = chat.notice {
        Button {
          picker = true
        } label: {
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
              .foregroundStyle(.orange)
            Text(notice)
              .foregroundStyle(.primary)
              .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
              .font(.caption2.bold())
              .foregroundStyle(.tertiary)
          }
          .font(.caption)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
      }

      if chat.video == nil, let activeDraft = studio.activeDraft, !chat.busy {
        HStack(spacing: 6) {
          Label(activeDraft.displayTitle, systemImage: "doc.text")
            .lineLimit(1)
            .truncationMode(.tail)
          if let flow = studio.selectedWorkflow {
            Text("·")
              .foregroundStyle(.tertiary)
            Label(flow.name, systemImage: "arrow.triangle.branch")
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.tint)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(.tint.opacity(0.1), in: Capsule())
        .padding(.horizontal, 16)
      }

      composer
    }
    .padding(.top, 6)
  }

  private var composer: some View {
    AgentComposer(
      text: chat.busy ? .constant("") : $chat.draft,
      attachments: chat.busy ? [] : chat.attachments,
      isStreaming: chat.busy,
      placeholder: chat.video == nil ? "Ask to create a flow, edit drafts, publish, or add an account…" : "Describe a change to this video…",
      history: chat.messages.filter { $0.role == .user }.map(\.plainText),
      onSend: { chat.send() },
      onStop: { chat.stop() },
      onAddAttachments: { chat.attach($0) },
      onRemoveAttachment: { chat.detach($0) }
    ) {
      HStack(spacing: 6) {
        Menu {
          ForEach(chat.video == nil ? AgentPromptSuggestion.all : AgentPromptSuggestion.video) { suggestion in
            Button(suggestion.title, systemImage: suggestion.icon) {
              chat.draft = suggestion.prompt
            }
          }
        } label: {
          Image(systemName: "lightbulb")
            .font(.body.weight(.semibold))
            .foregroundStyle(.tint)
            .frame(width: 24, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Prompt examples")

        Spacer(minLength: 0)

        Button {
          picker.toggle()
        } label: {
          HStack(spacing: 5) {
            Image(systemName: chat.source.icon)
              .foregroundStyle(.tint)
            Text(chat.modelName)
              .fontWeight(.semibold)
              .truncationMode(.middle)
            if let effort = chat.localEffortLabel {
              Text(effort)
                .fontWeight(.medium)
                .foregroundStyle(modelEffortAccent)
            }
            Image(systemName: "chevron.down")
              .font(.caption2.bold())
              .foregroundStyle(.secondary)
          }
          .font(.callout)
          .lineLimit(1)
          .padding(.horizontal, 10)
          .frame(height: 28)
          .background(.primary.opacity(0.07), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Choose coding agent or Flowcy model")
        .popover(isPresented: $picker, arrowEdge: .top) {
          AgentModelPickerPopover(chat: chat) { sheet in
            picker = false
            chat.sheet = sheet
          }
          .presentationCompactAdaptation(.popover)
        }
      }
      .disabled(chat.busy)
    }
    .padding(.horizontal, 4)
  }
}

// MARK: - Flowcy Subscription Sheet

private struct AgentFlowcySubscriptionSheet: View {
  let chat: StudioAgentChat
  @Environment(\.dismiss) private var dismiss
  @State private var showSignIn = false

  var body: some View {
    let flowcy = chat.flowcy
    VStack(spacing: 0) {
      HStack {
        Label("Flowcy Subscription", systemImage: "cloud")
          .font(.headline)
        Spacer()
        Button("Done") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(18)
      Divider()

      Form {
        Section("Account") {
          if flowcy.isSignedIn {
            LabeledContent("Status") {
              Label(FlowcySettingsView.accountName(flowcy.user), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            }
            LabeledContent("Available Models", value: "\(flowcy.models.count)")
          } else {
            LabeledContent("Status") {
              Label("Not signed in", systemImage: "person.crop.circle.badge.xmark")
                .foregroundStyle(.secondary)
            }
            Button("Sign in to Flowcy…") {
              showSignIn = true
            }
            .buttonStyle(.borderedProminent)
            .disabled(!flowcy.isConfigured)
          }
        }

        if flowcy.isSignedIn {
          Section("Allowance Usage") {
            FlowcyUsageView(flowcy: flowcy)
            Button("Refresh Usage & Models") {
              Task { await chat.refreshFlowcy() }
            }
            .disabled(flowcy.loadingUsage || flowcy.loadingModels)
          }
        }
      }
      .formStyle(.grouped)
    }
    .frame(minWidth: 420, idealWidth: 460, maxWidth: .infinity, minHeight: 420, idealHeight: 480, maxHeight: .infinity)
    .task {
      await chat.refreshFlowcy()
    }
    .sheet(isPresented: $showSignIn) {
      FlowcySignInSheet {
        Task { await chat.refreshFlowcy() }
      }
    }
  }
}

// MARK: - Styling & Supporting Views

private let agentAccent = Color(red: 0.38, green: 0.31, blue: 0.8)
private let agentAccentLight = Color(red: 0.52, green: 0.42, blue: 0.98)
private let modelEffortAccent = Color(red: 0.38, green: 0.47, blue: 1)

private struct AgentPromptSuggestion: Identifiable {
  let title: String
  let prompt: String
  let icon: String
  var id: String { title }

  static let createFlow = AgentPromptSuggestion(
    title: "Create a launch flow",
    prompt: "Create a new flow called Product Launch for X, LinkedIn, and YouTube with a rewrite step for each platform.",
    icon: "arrow.triangle.branch"
  )
  static let overview = AgentPromptSuggestion(
    title: "Show workspace overview",
    prompt: "Inspect my workspace and render a visual dashboard showing my drafts, flows, and connected accounts.",
    icon: "rectangle.grid.2x2"
  )
  static let publish = AgentPromptSuggestion(
    title: "Review & publish posts",
    prompt: "Check my active draft compositions, summarize what's ready, and open the publish confirmation sheet.",
    icon: "paperplane"
  )
  static let addAccount = AgentPromptSuggestion(
    title: "Connect a social account",
    prompt: "Help me connect a new publishing account.",
    icon: "person.badge.plus"
  )
  static let draftPost = AgentPromptSuggestion(
    title: "Draft an announcement",
    prompt: "Ask me a few quick questions about my announcement, then create a draft and tailored compositions for X and LinkedIn.",
    icon: "square.and.pencil"
  )
  static let updateFlow = AgentPromptSuggestion(
    title: "Update an existing flow",
    prompt: "List my saved flows and ask which one I want to update with a translation step.",
    icon: "slider.horizontal.3"
  )

  static let video = [
    AgentPromptSuggestion(title: "Make the opening stronger",
      prompt: "Redesign the first three seconds with a bolder hook and faster movement.", icon: "bolt"),
    AgentPromptSuggestion(title: "Improve the pacing",
      prompt: "Tighten the slow scenes, add smoother transitions and keep every scene moving.", icon: "metronome"),
    AgentPromptSuggestion(title: "Try a new visual style",
      prompt: "Suggest three visual styles that suit this video and let me choose one.", icon: "paintpalette"),
    AgentPromptSuggestion(title: "Change the music",
      prompt: "Replace the music with something calmer that leaves more room for the voice.", icon: "music.note"),
  ]
  static let featured = [createFlow, overview, publish, addAccount]
  static let all = [createFlow, overview, publish, addAccount, draftPost, updateFlow]
}

private struct AgentSuggestionRow: View {
  let suggestion: AgentPromptSuggestion
  @State private var hover = false

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: suggestion.icon)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(agentAccentLight)
        .frame(width: 28, height: 28)
        .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      Text(suggestion.title)
        .font(.callout.weight(.medium))
        .foregroundStyle(.primary)
        .multilineTextAlignment(.leading)
      Spacer(minLength: 0)
      Image(systemName: "arrow.up.left")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.tertiary)
        .opacity(hover ? 1 : 0.6)
    }
    .padding(8)
    .background(
      .primary.opacity(hover ? 0.07 : 0.035),
      in: RoundedRectangle(cornerRadius: 12, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(.primary.opacity(0.08))
    )
    .contentShape(Rectangle())
    .onHover { hover = $0 }
  }
}

private struct FineTextAgentBadge: View {
  let size: CGFloat

  var body: some View {
    Image(systemName: "sparkles")
      .font(.system(size: size * 0.45, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(
        LinearGradient(
          colors: [agentAccentLight, agentAccent],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        ),
        in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
      )
      .accessibilityHidden(true)
  }
}

private struct FineTextAssistantRow<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      FineTextAgentBadge(size: 22).padding(.top, 1)
      VStack(alignment: .leading, spacing: 10) {
        content
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct AgentHeaderIconButton: View {
  let title: String
  let systemImage: String
  let action: () -> Void
  @State private var hover = false

  init(_ title: String, systemImage: String, action: @escaping () -> Void) {
    self.title = title
    self.systemImage = systemImage
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(hover ? .primary : .secondary)
        .frame(width: 30, height: 30)
        .background(.primary.opacity(hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .help(title)
    .accessibilityLabel(title)
  }
}
