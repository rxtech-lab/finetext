import RxAgentSDK
import SwiftUI

private let agentAccent = Color(red: 0.38, green: 0.31, blue: 0.8)
private let agentAccentLight = Color(red: 0.52, green: 0.42, blue: 0.98)

/// The FineText Agent on Flowcy. It uses the same tools, cards and conversations as the Mac's agent window.
struct AgentPanel: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(StudioAgentChat.self) private var chat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let onClose: () -> Void
  @State private var showsSessions = false
  @State private var viewport: CGFloat = 0
  private static let latestID = "agent-latest"

  private var theme: AgentTheme {
    var theme = AgentTheme.compact
    theme.accent = agentAccent
    theme.userBubble = agentAccent
    theme.userText = .white
    theme.assistantText = .primary
    theme.secondaryText = .secondary
    theme.markdown.bodyColor = .primary
    theme.toolChrome = .primary.opacity(0.035)
    theme.toolBorder = .primary.opacity(0.13)
    theme.cornerRadius = 16
    theme.composerLines = 1...6
    return theme
  }

  var body: some View {
    @Bindable var chat = chat
    VStack(spacing: 0) {
      PanelHeader(title: "Assistant", onClose: onClose) {
        Group {
          if !chat.messages.isEmpty {
            Button("New Chat", systemImage: "square.and.pencil") {
              Haptics.tap()
              chat.startNewSession()
            }.modifier(PanelButton())
          }
          Button("Previous Chats", systemImage: "clock.arrow.circlepath") { showsSessions = true }.modifier(PanelButton())
          Button("Flowcy Account", systemImage: "person.crop.circle") { chat.sheet = .flowcy }.modifier(PanelButton())
        }.disabled(chat.busy)
      }
      Divider()
      if chat.messages.isEmpty && !chat.busy && chat.pendingQuestion == nil { welcome } else { transcript }
      footer
    }
    .background(Color(uiColor: .systemBackground))
    .tint(agentAccentLight)
    .agentTheme(theme)
    .animation(.snappy, value: chat.busy)
    .animation(.snappy, value: chat.pendingQuestion?.id)
    .animation(.snappy, value: chat.queue)
    .task { await chat.refreshFlowcy() }
    .onChange(of: chat.busy) { _, busy in if !busy { Haptics.success() } }
    .sheet(isPresented: $showsSessions) { AgentSessions(chat: chat) }
    .sheet(item: $chat.sheet) { _ in DismissableStack(title: "Flowcy") { FlowcyAccountView() } }
    .sheet(item: $chat.presentedDialogUI) { AgentUIDialogSheet(card: $0) }
    .sheet(item: $chat.pendingPublish, onDismiss: { chat.cancelPublish() }) { PublishConfirmation(prompt: $0) { chat.confirmPublish($0) } }
    .sheet(item: $chat.pendingAddAccount, onDismiss: { chat.cancelAddAccount() }) { prompt in
      ConnectAccount(accounts: studio.accounts, platform: prompt.initialPlatform) {
        chat.completeAddAccount(result: $0, alias: prompt.initialAlias.isEmpty ? nil : prompt.initialAlias)
      }
    }
    .alert("Assistant", isPresented: Binding(get: { chat.error != nil }, set: { if !$0 { chat.error = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(chat.error ?? "") }
  }

  // MARK: Empty state

  private var welcome: some View {
    ScrollView {
      VStack(spacing: 22) {
        VStack(spacing: 8) {
          AgentBadge(size: 52).padding(.bottom, 4)
          Text("What would you like to work on?").font(.title3.bold())
          Text("Edit drafts, find references, build flows, or publish after you confirm.")
            .font(.subheadline).foregroundStyle(Color.secondary)
          if !chat.flowcy.isSignedIn {
            Button("Sign In to Flowcy") { chat.sheet = .flowcy }
              .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 8)
          }
        }.multilineTextAlignment(.center)
        VStack(spacing: 8) {
          ForEach(AgentPromptSuggestion.featured) { suggestion in
            Button {
              Haptics.select()
              chat.draft = suggestion.prompt
            } label: {
              HStack(spacing: 12) {
                Image(systemName: suggestion.icon).foregroundStyle(.tint).frame(width: 24)
                Text(suggestion.title).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
              }
              .padding(.horizontal, 14).frame(minHeight: 48)
              .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 14))
              .contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }
      }
      .padding(20).frame(maxWidth: 480).frame(maxWidth: .infinity)
    }
    .defaultScrollAnchor(.center, for: .alignment)
    .scrollDismissesKeyboard(.interactively)
  }

  // MARK: Transcript

  private var lastPromptID: UUID? { chat.messages.last { $0.role == .user }?.id }

  private var transcript: some View {
    let split = chat.messages.lastIndex { $0.role == .user } ?? chat.messages.endIndex
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 18) {
          ForEach(chat.messages[..<split]) { row($0) }
          // The latest exchange fills the panel, so a new prompt starts at the top.
          VStack(alignment: .leading, spacing: 18) {
            ForEach(chat.messages[split...]) { row($0) }
            if chat.busy {
              reply(chat.streamingMessage, cards: chat.pendingUICards, changes: chat.pendingChanges)
              if chat.pendingQuestion == nil { AgentStreamingIndicator(isStreaming: true) }
            }
          }
          .frame(minHeight: max(0, viewport - 32), alignment: .top)
          .id(Self.latestID)
        }
        .padding(16)
        // A wide card must not push the rest of the conversation past the edge.
        .containerRelativeFrame(.horizontal)
      }
      .scrollDismissesKeyboard(.interactively)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
      .onChange(of: lastPromptID, initial: true) { old, id in
        guard id != nil else { return }
        if old == nil || reduceMotion { return proxy.scrollTo(Self.latestID, anchor: .top) }
        Task { withAnimation(.snappy) { proxy.scrollTo(Self.latestID, anchor: .top) } }
      }
    }
  }

  @ViewBuilder private func row(_ message: AgentMessage) -> some View {
    if message.role == .user {
      AgentMessageRow(item: .message(message))
    } else {
      reply(message, cards: chat.uiCardsByMessageID[message.id] ?? [], changes: chat.changesByMessageID[message.id] ?? [])
    }
  }

  private func reply(_ message: AgentMessage?, cards: [AgentUICard], changes: [DraftChange]) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if let message, !message.blocks.isEmpty { AgentMessageRow(item: .message(message)) }
      ForEach(cards) { card in AgentUICardView(card: card) { chat.presentedDialogUI = $0 } }
      ForEach(changes) { DraftChangeCard(change: $0) }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  // MARK: Composer

  private var footer: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let prompt = chat.pendingQuestion {
        ScrollView {
          AgentQuestionCardView(prompt: prompt, onSubmit: { chat.answerQuestion($0) }, onCancel: { chat.cancelQuestion() })
        }
        .frame(maxHeight: 340).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .transition(.move(edge: .bottom).combined(with: .opacity))
      }
      if let notice = chat.notice, !chat.messages.isEmpty || chat.flowcy.isSignedIn {
        Button { chat.sheet = .flowcy } label: {
          Label(notice, systemImage: "exclamationmark.circle.fill").font(.footnote).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain).padding(.horizontal, 14)
      }
      if !chat.queue.isEmpty { AgentQueueView(chat: chat).padding(.horizontal, 14) }
      if let draft = studio.activeDraft, !chat.busy {
        Label(draft.displayTitle, systemImage: "doc.text").font(.caption.weight(.medium)).lineLimit(1)
          .foregroundStyle(.tint).padding(.horizontal, 10).frame(height: 26)
          .background(.tint.opacity(0.1), in: Capsule())
          .padding(.horizontal, 16)
          .accessibilityLabel("Working on \(draft.displayTitle)")
      }
      composer
    }.padding(.top, 8)
  }

  private var composer: some View {
    @Bindable var chat = chat
    return AgentComposer(
      text: chat.busy ? .constant("") : $chat.draft,
      attachments: chat.busy ? [] : chat.attachments,
      isStreaming: chat.busy,
      placeholder: "Ask about your drafts and flows…",
      history: chat.messages.filter { $0.role == .user }.map(\.plainText),
      onSend: {
        Haptics.tap()
        chat.send()
      },
      onStop: { chat.stop() },
      onAddAttachments: { chat.attach($0) },
      onRemoveAttachment: { chat.detach($0) }
    ) {
      HStack(spacing: 6) {
        Menu("Prompt Examples", systemImage: "lightbulb") {
          ForEach(AgentPromptSuggestion.all) { suggestion in
            Button(suggestion.title, systemImage: suggestion.icon) { chat.draft = suggestion.prompt }
          }
        }.labelStyle(.iconOnly).frame(minWidth: 32, minHeight: 32)
        Spacer(minLength: 0)
        Menu {
          Picker("Model", selection: Binding(get: { chat.flowcyModel }, set: { chat.choose(flowcy: $0) })) {
            ForEach(chat.flowcy.models) { Text($0.alias).tag($0.modelId) }
          }
          Button("Flowcy Account…", systemImage: "person.crop.circle") { chat.sheet = .flowcy }
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "cloud").foregroundStyle(.tint)
            Text(chat.modelName).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
          }
          .font(.subheadline).padding(.horizontal, 12).frame(height: 32)
          .background(.fill.tertiary, in: Capsule())
        }
        .foregroundStyle(.primary)
        .accessibilityLabel("Model, \(chat.modelName)")
      }.disabled(chat.busy)
    }.padding(.horizontal, 4)
  }
}

private struct AgentBadge: View {
  let size: CGFloat

  var body: some View {
    Image(systemName: "sparkles").font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(LinearGradient(colors: [agentAccentLight, agentAccent], startPoint: .topLeading, endPoint: .bottomTrailing),
                  in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
      .accessibilityHidden(true)
  }
}

private struct AgentSessions: View {
  @Environment(\.dismiss) private var dismiss
  let chat: StudioAgentChat
  @State private var search = ""
  @State private var deleting: AgentChatSession?

  var body: some View {
    let query = search.trimmed
    let sessions = chat.sessions.filter {
      query.isEmpty || $0.title.localizedStandardContains(query) || $0.preview.localizedStandardContains(query)
    }
    DismissableStack(title: "Chats") {
      List(sessions) { session in
        Button {
          chat.open(session)
          dismiss()
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(session.title).font(.headline).foregroundStyle(Color.primary).lineLimit(1)
              if session.id == chat.sessionID { Text("Current").font(.caption.weight(.semibold)).foregroundStyle(.tint) }
            }
            if !session.preview.isEmpty { Text(session.preview).font(.subheadline).lineLimit(2) }
            Text(session.updatedAt, format: .relative(presentation: .named)).font(.caption)
          }.foregroundStyle(.secondary)
        }
        .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { deleting = session }.tint(.red) }
        .contextMenu { Button("Delete Chat…", systemImage: "trash", role: .destructive) { deleting = session } }
      }
      .searchable(text: $search, prompt: "Search chats")
      .overlay {
        if chat.sessions.isEmpty {
          ContentUnavailableView("No Chats Yet", systemImage: "bubble.left.and.bubble.right",
                                 description: Text("Your conversations are saved here."))
        } else if sessions.isEmpty { ContentUnavailableView.search(text: search) }
      }
      .confirmationDialog("Delete “\(deleting?.title ?? "")”?",
                          isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
        Button("Delete Chat", role: .destructive) {
          if let deleting { chat.delete(deleting) }
          deleting = nil
        }
      } message: { Text("Drafts, versions and flows made in this chat are kept.") }
    }
  }
}

/// Nothing the assistant prepares goes out until the user confirms it here.
private struct PublishConfirmation: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let prompt: AgentPublishConfirmationPrompt
  let onConfirm: ([(composition: PlatformComposition, accountID: UUID)]) -> Void
  @State private var choices: [UUID: UUID]

  init(prompt: AgentPublishConfirmationPrompt, onConfirm: @escaping ([(composition: PlatformComposition, accountID: UUID)]) -> Void) {
    self.prompt = prompt
    self.onConfirm = onConfirm
    _choices = State(initialValue: prompt.initialChoices)
  }

  var body: some View {
    let accounts = studio.accounts, assets = studio.mediaAssets
    let rows = prompt.compositions.filter(\.selectedForPublish).map { post in
      let account = accounts.publishingAccount(for: post.platform, id: choices[post.id] ?? post.accountID)
      let blocker = studio.publishingService.validate(composition: post, mediaAssets: assets.filter { post.mediaAssetIDs.contains($0.id) },
                                                      account: account).first { $0.severity == .blocker }
      return (post: post, account: account, blocker: blocker?.message)
    }
    let eligible = rows.compactMap { row in row.blocker == nil ? row.account.map { (composition: row.post, accountID: $0.id) } : nil }
    EditorSheet(title: "Confirm Publishing", action: "Publish \(eligible.count)", disabled: eligible.isEmpty, save: {
      onConfirm(eligible)
      dismiss()
    }) {
      ForEach(rows, id: \.post.id) { row in
        let options = accounts.filter { $0.platform == row.post.platform }
        Section {
          Label(row.post.destinationName, systemImage: row.post.destinationSymbol).font(.headline)
          Text(row.post.title.isEmpty ? row.post.outputCaption : row.post.title).lineLimit(4).foregroundStyle(.secondary)
          Picker("Account", selection: Binding(get: { row.account?.id }, set: { choices[row.post.id] = $0 })) {
            if row.account == nil { Text(options.isEmpty ? "No connected account" : "Choose account…").tag(nil as UUID?) }
            ForEach(options) { Text($0.accountLabel).tag(Optional($0.id)) }
          }.disabled(options.isEmpty)
        } footer: {
          if let reason = row.blocker {
            Label("Excluded · \(reason)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
          } else {
            Text("\(row.post.visibility.displayName) · \(row.post.mediaAssetIDs.count) media\(row.post.platform == .x ? " · Metered API" : "")")
          }
        }
      }
      Section {} footer: { Text("Publishes immediately to the selected accounts.") }
    }
  }
}
