import RxAgentSDK
import SwiftUI

// The cards shared by a step's Create chat and its Refine chat, so both read as one conversation.

enum AgentCardLayout {
  static let spacing: CGFloat = 14
  static let padding: CGFloat = 20
}

/// A scrolling chat that follows new output until the reader scrolls up or sends something.
struct AgentCardList<Content: View>: View {
  /// The id of the reader's latest prompt. A new one scrolls to the top and stays there.
  var latest: UUID?
  @ViewBuilder let content: Content
  @State private var position = ScrollPosition(edge: .bottom)
  @State private var following = true
  @State private var atBottom = true

  private struct Metrics: Equatable {
    let offset, bottom, height: CGFloat
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: AgentCardLayout.spacing) { content }
        .scrollTargetLayout()
        .padding(AgentCardLayout.padding)
    }
    .scrollPosition($position)
    .onScrollGeometryChange(for: Metrics.self) { geometry in
      Metrics(offset: geometry.visibleRect.minY, bottom: geometry.visibleRect.maxY, height: geometry.contentSize.height)
    } action: { old, new in
      atBottom = new.bottom >= new.height - 1
      if atBottom {
        // A new prompt also ends at the bottom. Only the reader resumes following from there.
        if position.isPositionedByUser { following = true }
      } else if new.offset < old.offset {
        following = false
      } else if following && new.height > old.height {
        position.scrollTo(edge: .bottom)
      }
    }
    .onChange(of: latest) { _, id in
      guard let id else { return }
      following = false
      Task { withAnimation(.snappy) { position.scrollTo(id: id, anchor: .top) } }
    }
    .overlay(alignment: .bottom) {
      if !following && !atBottom {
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

/// One entry from a step's Create chat.
struct AgentEntryCard: View {
  let entry: AgentActivity.Entry

  var body: some View {
    switch entry.kind {
    case let .tool(tool, attempt, state):
      AgentToolCard(symbol: Self.symbol(tool), title: Self.title(tool),
                    attempt: attempt, model: entry.title, date: entry.date, state: state) {
        if !entry.summary.isEmpty { Text(verbatim: entry.summary).font(.callout) }
        toolDetails(tool)
      }
    case .request:
      AgentRequestCard(title: entry.title) {
        DisclosureGroup("Prompt") {
          Text(entry.text)
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
        .font(.callout)
      }
    case .reply:
      AgentReplyCard(title: entry.title, date: entry.date, streaming: entry.streaming) {
        if entry.text.isEmpty && !entry.thinking.isEmpty {
          AgentLiveOutput(text: "", thinking: entry.thinking)
        } else if entry.text.isEmpty {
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
    case .status:
      Label(entry.text, systemImage: "film")
        .font(.callout)
        .foregroundStyle(.secondary)
    case .problem:
      AgentProblemLabel(text: entry.text)
    }
  }

  @ViewBuilder private func toolDetails(_ tool: AgentActivity.Tool) -> some View {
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
    } else if entry.streaming {
      AgentLiveOutput(text: entry.text, thinking: entry.thinking)
    } else if !entry.text.isEmpty {
      AgentCodeDisclosure(title: disclosureTitle(tool), text: entry.text)
    }
  }

  private func disclosureTitle(_ tool: AgentActivity.Tool) -> LocalizedStringKey {
    switch tool {
    case .scriptAndScore: "Reply"
    case .motionDesign: MotionSource.isRevision(entry.text) ? "Changes" : "Animation code"
    case .motionEdit: "Changes"
    case .cutaways: "Timing"
    }
  }

  private static func title(_ tool: AgentActivity.Tool) -> LocalizedStringKey {
    switch tool {
    case .scriptAndScore: "Script and score"
    case .motionDesign: "Motion design"
    case .motionEdit: "Edit the animation"
    case .cutaways: "Place cutaways"
    }
  }

  private static func symbol(_ tool: AgentActivity.Tool) -> String {
    switch tool {
    case .scriptAndScore: "text.badge.star"
    case .motionDesign: "film.stack"
    case .motionEdit: "wand.and.sparkles"
    case .cutaways: "rectangle.on.rectangle"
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

/// One message from a Refine chat, in the same cards.
struct AgentMessageCards: View {
  let message: AgentMessage
  let model: String
  /// False once the turn is over. A tool without a result was then stopped.
  var running = false

  var body: some View {
    if message.role == .user {
      AgentRequestCard(title: "You") {
        Text(verbatim: message.plainText)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        if !message.attachments.isEmpty {
          Label("\(message.attachments.count) attached", systemImage: "paperclip")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    } else {
      ForEach(message.blocks) { block in
        let latest = block.id == message.blocks.last?.id
        switch block {
        case .text(_, let text):
          if !text.trimmed.isEmpty {
            AgentReplyCard(title: model, date: message.timestamp, streaming: running && latest) {
              Text(Self.markdown(text))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        case .thinking(_, let text):
          if running && latest {
            AgentReplyCard(title: model, date: message.timestamp, streaming: true) {
              AgentLiveOutput(text: "", thinking: text)
            }
          }
        case .toolCall(let call):
          tool(call, latest: latest)
        }
      }
      if running && message.blocks.isEmpty {
        AgentReplyCard(title: model, date: message.timestamp, streaming: true) {
          Text("Thinking…").foregroundStyle(.secondary)
        }
      }
    }
  }

  private static func markdown(_ text: String) -> AttributedString {
    (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
  }

  @ViewBuilder private func tool(_ call: AgentToolCall, latest: Bool) -> some View {
    let name = MCPToolName.bare(call.name)
    // The agent sees the error and tries again, unless the turn ended there.
    let state: AgentActivity.ToolState = call.isError ? (running || !latest ? .retried : .failed)
      : call.isComplete ? .completed : running ? .running : .cancelled
    AgentToolCard(symbol: Self.symbol(name), title: Self.title(name), model: model, date: message.timestamp, state: state) {
      details(call, name: name)
    }
    if call.isError, let result = call.result?.trimmed, !result.isEmpty {
      AgentProblemLabel(text: String(result.prefix(600)))
    }
  }

  @ViewBuilder private func details(_ call: AgentToolCall, name: String) -> some View {
    let value = { (key: String) in call.input[key]?.stringValue ?? "" }
    switch name {
    case "edit_video" where !MotionEdit.list { call.input[$0] }.isEmpty:
      AgentCodeDisclosure(title: "Changes", text: MotionSource.changes(MotionEdit.list { call.input[$0] }))
    case "write_video" where !MotionFile.list { call.input[$0] }.isEmpty:
      AgentCodeDisclosure(title: "Animation code", text: MotionFiles(project: MotionFile.list { call.input[$0] }).listing)
    case "set_narration" where !value("script").isEmpty:
      AgentCodeDisclosure(title: "Script", text: value("script"))
    case "set_music" where !value("prompt").isEmpty:
      AgentCodeDisclosure(title: "Direction", text: value("prompt"))
    case "ask_user":
      if let card = call.uiCard {
        DisclosureGroup("Question") { AgentJSONUIView(spec: card.spec).padding(.top, 8) }
          .font(.callout)
      }
    default:
      EmptyView()
    }
  }

  private static func title(_ name: String) -> LocalizedStringKey {
    switch name {
    case "get_video": "Read the video"
    case "edit_video": "Edit the animation"
    case "write_video": "Motion design"
    case "set_narration": "Narration"
    case "set_music": "Music"
    case "render_video": "Render"
    case "ask_user": "Question for you"
    default: LocalizedStringKey(AgentToolTitle.title(name))
    }
  }

  private static func symbol(_ name: String) -> String {
    switch name {
    case "get_video": "doc.text.magnifyingglass"
    case "edit_video": "wand.and.sparkles"
    case "write_video": "film.stack"
    case "set_narration": "mic"
    case "set_music": "music.note"
    case "render_video": "play.rectangle"
    case "ask_user": "questionmark.bubble"
    default: "wrench.and.screwdriver"
    }
  }
}

struct AgentToolCard<Details: View>: View {
  let symbol: String
  let title: LocalizedStringKey
  var attempt = 1
  let model: String
  let date: Date
  let state: AgentActivity.ToolState
  @ViewBuilder let details: Details

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Image(systemName: symbol)
          .font(.title3)
          .foregroundStyle(.tint)
          .frame(width: 36, height: 36)
          .background(.tint.opacity(0.1), in: .rect(cornerRadius: 9))
        VStack(alignment: .leading, spacing: 3) {
          HStack {
            Text(title).fontWeight(.semibold)
            if attempt > 1 {
              Text("Attempt \(attempt)").foregroundStyle(.secondary)
            }
          }
          HStack(spacing: 6) {
            if !model.isEmpty {
              Text(verbatim: model).lineLimit(1).truncationMode(.middle)
              Text("·")
            }
            Text(date, style: .time)
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        Spacer()
        status
          .font(.callout.weight(.medium))
          .labelStyle(.titleAndIcon)
          .fixedSize()
      }
      details
    }
    .padding(14)
    .background(.background.secondary, in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
  }

  @ViewBuilder private var status: some View {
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
}

struct AgentRequestCard<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(title, systemImage: "arrow.up.circle.fill")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.tint)
      content
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
  }
}

struct AgentReplyCard<Content: View>: View {
  let title: String
  let date: Date
  let streaming: Bool
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Label(title, systemImage: "sparkles")
          .font(.subheadline.weight(.semibold))
        if streaming { ProgressView().controlSize(.small) }
        Spacer()
        Text(date, style: .time)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      content
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
  }
}

struct AgentProblemLabel: View {
  let text: String

  var body: some View {
    Label {
      Text("Sent back to fix: \(text)")
    } icon: {
      Image(systemName: "exclamationmark.triangle.fill")
    }
    .font(.callout)
    .foregroundStyle(.orange)
  }
}

struct AgentCodeDisclosure: View {
  let title: LocalizedStringKey
  let text: String

  var body: some View {
    DisclosureGroup(title) {
      ScrollView {
        Text(verbatim: text)
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(10)
      }
      .frame(maxHeight: 320)
      .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
      .padding(.top, 8)
    }
    .font(.callout)
  }
}

/// The newest lines in a fixed height. An animation can be thousands of lines, too many to lay out for every token.
struct AgentLiveOutput: View {
  let text: String
  let thinking: String

  var body: some View {
    let writing = !text.isEmpty
    let tail = String((writing ? text : thinking).suffix(2500))
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(writing ? "Writing…" : "Thinking…")
        Spacer()
        if writing { Text(Int64(text.utf8.count), format: .byteCount(style: .file)).monospacedDigit() }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      if !tail.isEmpty {
        Text(verbatim: tail)
          .font(writing ? .caption.monospaced() : .callout)
          .foregroundStyle(writing ? .primary : .secondary)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(10)
          .frame(height: 200, alignment: .bottomLeading)
          .clipped()
          .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
      }
    }
  }
}
