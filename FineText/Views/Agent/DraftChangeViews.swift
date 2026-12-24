import SwiftUI

/// A draft edit made during a reply, with its diff and a way back.
struct DraftChangeCard: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.openWindow) private var openWindow
  let change: DraftChange
  @State private var showsAll = false
  @State private var confirmsUndo = false
  private static let previewRows = 6

  private var draft: ContentDraft? { studio.drafts.first { $0.id == change.draftID } }

  private func undone(_ draft: ContentDraft) -> Bool {
    let kept = draft.references.contains { reference in change.references.contains { $0.id == reference.id } }
    return !kept && (change.before == change.after || draft.originalText == change.before)
  }

  var body: some View {
    let diff = TextDiff(from: change.before, to: change.after, context: 0)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "doc.badge.gearshape").foregroundStyle(.tint)
        VStack(alignment: .leading, spacing: 1) {
          Text(change.draftTitle).font(.callout.weight(.semibold)).lineLimit(1)
          let detail = [change.version.map { "Version \($0)" }, change.note.isEmpty ? nil : change.note].compactMap { $0 }
          if !detail.isEmpty {
            Text(detail.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
          }
        }
        Spacer(minLength: 8)
        if change.before != change.after { DraftDiffCounts(diff: diff) }
      }
      .padding(12)
      Divider()
      VStack(alignment: .leading, spacing: 10) {
        if change.before != change.after {
          DraftDiffView(diff: diff, limit: Self.previewRows)
        }
        ForEach(change.references) { reference in
          DraftReferencePreviewButton(reference: reference) {
            Label {
              VStack(alignment: .leading, spacing: 1) {
                Text(reference.displayTitle).font(.callout.weight(.medium)).lineLimit(2)
                Text(reference.webURL?.host ?? "Reference").font(.caption).foregroundStyle(.secondary)
              }
            } icon: {
              Image(systemName: "quote.opening").foregroundStyle(.green)
            }
          }
          .accessibilityLabel("Added reference \(reference.displayTitle)")
        }
      }
      .padding(12)
      Divider()
      HStack(spacing: 14) {
        if change.before != change.after {
          Button("View Diff", systemImage: "plus.forwardslash.minus") { showsAll = true }
        }
        if let draft {
          Button("Open Draft", systemImage: "arrow.up.forward.square") {
            studio.editDraft(draft)
            #if os(macOS)
            openWindow(id: AppNavigation.workspaceID)
            #endif
          }
          Spacer(minLength: 0)
          if undone(draft) {
            Text("Undone").foregroundStyle(.secondary)
          } else {
            Button("Undo", systemImage: "arrow.uturn.backward") {
              if draft.originalText == change.after { studio.undoChange(change) } else { confirmsUndo = true }
            }
          }
        } else {
          Spacer(minLength: 0)
          Text("Draft deleted").foregroundStyle(.secondary)
        }
      }
      .font(.callout)
      .buttonStyle(.borderless)
      #if os(iOS)
      .labelStyle(.titleOnly)
      #endif
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
    }
    .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.13)))
    .sheet(isPresented: $showsAll) {
      DraftChangeSheet(change: change)
    }
    .confirmationDialog("Undo this change?", isPresented: $confirmsUndo) {
      Button("Undo and Replace Current Text", role: .destructive) { studio.undoChange(change) }
    } message: {
      Text("The draft changed after this edit. The current text stays in the version history.")
    }
  }
}

private struct DraftChangeSheet: View {
  @Environment(\.dismiss) private var dismiss
  let change: DraftChange

  var body: some View {
    let diff = TextDiff(from: change.before, to: change.after, context: .max / 2)
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Text(change.draftTitle).font(.headline).lineLimit(1)
        DraftDiffCounts(diff: diff)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(18)
      Divider()
      ScrollView {
        DraftDiffView(diff: diff).padding(18)
      }
      .frame(maxHeight: .infinity)
    }
    #if os(macOS)
    .frame(minWidth: 520, idealWidth: 620, maxWidth: .infinity, minHeight: 420, idealHeight: 560, maxHeight: .infinity)
    #endif
  }
}

/// Selected passages waiting above the composer.
struct AgentQueueView: View {
  @Bindable var chat: StudioAgentChat

  var body: some View {
    let queue = chat.queue
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("\(queue.count) queued edit\(queue.count == 1 ? "" : "s")").font(.caption.weight(.semibold))
        Spacer()
        Button(chat.busy ? chat.sendsQueueNext ? "Sending Next" : "Send Next" : queue.count == 1 ? "Send" : "Send All",
               systemImage: chat.sendsQueueNext ? "checkmark" : "arrow.up") { chat.sendQueue() }
          .controlSize(.small)
          .buttonStyle(.borderedProminent)
          .help(chat.busy ? "Send these edits when the current reply ends" : "Send these edits with your message")
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      Divider()
      ScrollView {
        VStack(spacing: 0) {
          ForEach(queue) { request in
            HStack(spacing: 10) {
              Image(systemName: request.action.symbolName).foregroundStyle(.tint).frame(width: 18)
              VStack(alignment: .leading, spacing: 1) {
                Text(request.title).font(.callout.weight(.medium)).lineLimit(1)
                Text(request.passage).font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
              Spacer(minLength: 0)
              Button("Remove \(request.title)", systemImage: "xmark") { chat.removeQueued(request) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Remove from queue")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .help("\(request.draftTitle)\n\n\(request.passage)")
          }
        }
      }
      .frame(maxHeight: 150)
      .fixedSize(horizontal: false, vertical: true)
    }
    .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.tint.opacity(0.2)))
  }
}

#if os(macOS)
struct AgentSessionsSheet: View {
  @Environment(\.dismiss) private var dismiss
  let chat: StudioAgentChat
  @State private var search = ""
  @State private var deleting: AgentChatSession?

  private var matches: [AgentChatSession] {
    let query = search.trimmed
    guard !query.isEmpty else { return chat.sessions }
    return chat.sessions.filter { $0.title.localizedStandardContains(query) || $0.preview.localizedStandardContains(query) }
  }

  var body: some View {
    let sessions = matches
    VStack(spacing: 0) {
      HStack {
        Text("Chats").font(.headline)
        Spacer()
        TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 180)
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(18)
      Divider()
      List(sessions) { session in
        row(session)
      }
      .overlay {
        if chat.sessions.isEmpty {
          ContentUnavailableView("No Chats Yet", systemImage: "bubble.left.and.bubble.right",
                                 description: Text("Your conversations are saved here."))
        } else if sessions.isEmpty {
          ContentUnavailableView.search(text: search)
        }
      }
    }
    .frame(minWidth: 420, idealWidth: 460, maxWidth: .infinity, minHeight: 440, idealHeight: 540, maxHeight: .infinity)
    .confirmationDialog("Delete “\(deleting?.title ?? "")”?",
                        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                        titleVisibility: .visible) {
      Button("Delete Chat", role: .destructive) {
        if let deleting { chat.delete(deleting) }
        deleting = nil
      }
    } message: {
      Text("Drafts, versions and flows made in this chat are kept.")
    }
  }

  private func row(_ session: AgentChatSession) -> some View {
    HStack(spacing: 10) {
      Button {
        chat.open(session)
        dismiss()
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          HStack {
            Text(session.title).font(.callout.weight(.medium)).lineLimit(1)
            if session.id == chat.sessionID {
              Text("Current").font(.caption2.weight(.semibold)).foregroundStyle(.tint)
            }
          }
          if !session.preview.isEmpty { Text(session.preview).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
          Text(session.updatedAt, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      Button("Delete \(session.title)", systemImage: "trash") { deleting = session }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Delete this chat")
    }
    .padding(.vertical, 5)
    .contextMenu { Button("Delete Chat…", role: .destructive) { deleting = session } }
  }
}
#endif
