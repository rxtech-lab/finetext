import SwiftData
import SwiftUI

/// Shared list column for the two libraries. Each owns its search and selection.
struct LibraryColumn<Content: View>: View {
  let prompt: String
  @Binding var searchText: String
  @ViewBuilder let content: Content

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField(prompt, text: $searchText)
          .textFieldStyle(.plain)
        if !searchText.isEmpty {
          Button {
            searchText = ""
          } label: {
            Label("Clear search", systemImage: "xmark.circle.fill")
          }
          .buttonStyle(.borderless)
          .labelStyle(.iconOnly)
        }
      }
      .padding(14)
      Divider()
      content
        .listStyle(.inset)
    }
    .frame(maxHeight: .infinity)
  }
}

struct DraftsView: View {
  @Environment(StudioController.self) private var studio
  @State private var searchText = ""
  @State private var selectedDraftID: UUID?
  @State private var pendingDeleteDraft: ContentDraft?

  private var filteredDrafts: [ContentDraft] {
    let q = searchText.trimmed
    guard !q.isEmpty else { return studio.drafts }
    return studio.drafts.filter {
      $0.displayTitle.localizedStandardContains(q)
        || $0.plainText.localizedStandardContains(q)
        || $0.originalText.localizedStandardContains(q)
    }
  }

  private func open(_ draft: ContentDraft, in destination: StudioDestination) {
    studio.activeDraft = draft
    studio.activeRun = studio.runs.first { $0.id == draft.latestRunID }
    studio.selectedWorkflowID = destination == .flows ? studio.activeRun?.workflowID ?? draft.selectedWorkflowID : draft.selectedWorkflowID
    studio.selectedDestination = destination
  }

  var body: some View {
    let drafts = filteredDrafts
    HStack(spacing: 0) {
      LibraryColumn(prompt: "Search drafts", searchText: $searchText) {
        List(drafts, selection: $selectedDraftID) { draft in
          VStack(alignment: .leading, spacing: 6) {
            Text(draft.displayTitle)
              .font(.headline)
              .lineLimit(1)
            Text(draft.plainText.trimmed.isEmpty ? "Empty draft" : draft.plainText)
              .foregroundStyle(.secondary)
              .lineLimit(2)
            HStack {
              Text(draft.updatedAt, format: .relative(presentation: .named))
              Spacer()
              if let run = studio.runs.first(where: { $0.id == draft.latestRunID }) {
                Label(run.status.displayName, systemImage: "circle.fill")
                  .foregroundStyle(statusColor(run.status))
              }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
          }
          .padding(.vertical, 8)
          .tag(draft.id)
          .contextMenu {
            Button("Open in Editor") { open(draft, in: .newText) }
            Button("Export Markdown…") { studio.exportDraft(draft) }
            Divider()
            Button("Delete Draft", role: .destructive) { pendingDeleteDraft = draft }
          }
        }
        .onChange(of: drafts.map(\.id), initial: true) { _, ids in
          if let selectedDraftID, ids.contains(selectedDraftID) { return }
          if let activeID = studio.activeDraft?.id, ids.contains(activeID) {
            selectedDraftID = activeID
          } else {
            selectedDraftID = ids.first
          }
        }
      }
      .frame(width: 280)

      Divider()

      Group {
        if let draft = drafts.first(where: { $0.id == selectedDraftID }) {
          detailPane(for: draft)
            .id(draft.id)
        } else if !drafts.isEmpty {
          ContentUnavailableView("Select a Draft", systemImage: "doc.on.doc")
        } else if !searchText.trimmed.isEmpty {
          ContentUnavailableView.search(text: searchText)
        } else {
          ContentUnavailableView("No Drafts", systemImage: "doc.on.doc",
            description: Text("Use New Draft to start writing in the editor."))
        }
      }
      .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
    }
    .confirmationDialog(
      "Delete this draft?",
      isPresented: Binding(
        get: { pendingDeleteDraft != nil },
        set: { if !$0 { pendingDeleteDraft = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Delete Draft", role: .destructive) {
        if let draft = pendingDeleteDraft { studio.deleteDraft(draft) }
        pendingDeleteDraft = nil
      }
    } message: {
      Text("The draft and its unsent edits will be removed. Published posts remain in Published history.")
    }
  }

  @ViewBuilder
  private func detailPane(for draft: ContentDraft) -> some View {
    let run = draft.latestRunID.flatMap { id in studio.runs.first { $0.id == id } }
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 4) {
            Text(draft.displayTitle)
              .font(.title2.weight(.semibold))
            Text("Updated \(draft.updatedAt.formatted(date: .long, time: .shortened))")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Button("Open in Editor") { open(draft, in: .newText) }
          .buttonStyle(.borderedProminent)
          Button("Export") {
            studio.exportDraft(draft)
          }
          .buttonStyle(.bordered)
          Button(role: .destructive) {
            pendingDeleteDraft = draft
          } label: {
            Label("Delete Draft", systemImage: "trash").labelStyle(.iconOnly)
          }
          .buttonStyle(.bordered)
        }

        if let run {
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Label("\(run.workflowName) v\(run.workflowVersionNumber)", systemImage: "arrow.triangle.branch")
                .font(.headline)
              Spacer()
              Text("\(run.completedStepCount) of \(run.totalActiveStepCount) complete")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            ProgressView(value: Double(run.completedStepCount), total: Double(max(1, run.totalActiveStepCount)))

            HStack(spacing: 10) {
              if [.interrupted, .paused, .stopped, .failed].contains(run.status) {
                Button {
                  open(draft, in: .drafts)
                  Task { await studio.resumeRun(run) }
                } label: {
                  Label("Resume Flow", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(studio.isExecutingFlow)
              }
              Button("Review Results") {
                open(draft, in: .composer)
              }
              .buttonStyle(.bordered)

              Button("Inspect Flow Run") {
                open(draft, in: .flows)
              }
              .buttonStyle(.bordered)
            }
          }
          .padding(14)
          .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
          .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
        }

        Divider()
        if !draft.enabledPlatforms.isEmpty {
          Label(draft.enabledPlatforms.map(\.displayName).joined(separator: ", "), systemImage: "paperplane")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        if draft.plainText.trimmed.isEmpty {
          Text("No content yet.")
            .font(.system(size: 16))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          Text(DraftMarkdown.swiftUIAttributedString(fromMarkdown: draft.originalText))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(28)
    }
  }

  private func statusColor(_ status: WorkflowRunStatus) -> Color {
    switch status {
    case .completed: .green
    case .running: .blue
    case .interrupted, .needsReview, .paused, .stopped: .orange
    case .failed: .red
    case .idle: .secondary
    }
  }
}

/// Browsing Quick Edit sessions never changes the active draft or menu bar selection.
struct MenuBarHistoryView: View {
  @State private var searchText = ""
  @State private var limit = HistoryStore.pageSize

  var body: some View {
    MenuBarHistoryResults(searchText: $searchText, limit: $limit)
      .onChange(of: searchText) { limit = HistoryStore.pageSize }
  }
}

private struct MenuBarHistoryResults: View {
  @Environment(StudioController.self) private var studio
  @Environment(Workspace.self) private var workspace
  @Binding var searchText: String
  @Binding var limit: Int
  @Query private var sessions: [RefinementSession]
  @State private var selection: UUID?

  init(searchText: Binding<String>, limit: Binding<Int>) {
    _searchText = searchText
    _limit = limit
    // Fetch one extra session so the last page never offers an empty next page.
    _sessions = Query(HistoryStore.descriptor(query: searchText.wrappedValue.trimmed, limit: limit.wrappedValue + 1))
  }

  var body: some View {
    let results = sessions.prefix(limit)
    HSplitView {
      LibraryColumn(prompt: LocalizableKey.searchHistory.string, searchText: $searchText) {
        List(selection: $selection) {
          ForEach(results) { session in
            VStack(alignment: .leading, spacing: 6) {
              Text(session.title).font(.headline).lineLimit(1)
              Text(LocalizableKey.sessionCounts.format(session.rewrites.count, session.translations.count, session.images.count))
                .font(.caption)
                .foregroundStyle(.secondary)
              HStack {
                Text(session.updatedAt, format: .relative(presentation: .named))
                  .foregroundStyle(.secondary)
                Spacer()
                if session.id == workspace.session.id {
                  Label(LocalizableKey.current.string, systemImage: "menubar.rectangle")
                }
              }
              .font(.caption)
            }
            .padding(.vertical, 8)
            .tag(session.id)
          }
          if sessions.count > limit {
            Button("Load More") { limit += HistoryStore.pageSize }
              .frame(maxWidth: .infinity)
          }
        }
        .onChange(of: results.map(\.id), initial: true) { _, ids in
          if let selection, ids.contains(selection) { return }
          selection = ids.first
        }
      }
      .frame(minWidth: 280, idealWidth: 324, maxWidth: 400)

      Group {
        if let session = results.first(where: { $0.id == selection }) {
          preview(session).id(session.id)
        } else if !results.isEmpty {
          ContentUnavailableView("Select a Session", systemImage: "clock.arrow.circlepath")
        } else if !searchText.trimmed.isEmpty {
          ContentUnavailableView.search(text: searchText)
        } else {
          ContentUnavailableView(LocalizableKey.noSessionsYet.string, systemImage: "clock.arrow.circlepath",
            description: Text("Use Quick Edit in the menu bar to start a session. Sessions stay separate from Drafts."))
        }
      }
      .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func preview(_ session: RefinementSession) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 6) {
          Label(LocalizableKey.quickEdit.string, systemImage: "menubar.rectangle")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
          Text(session.title).font(.title2.weight(.semibold))
          Text(session.updatedAt, format: .dateTime.year().month().day().hour().minute())
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if !session.originalText.trimmed.isEmpty {
          Divider()
          HStack {
            Label(LocalizableKey.original.string, systemImage: "doc.text").font(.headline)
            Spacer()
            Button("Create Draft from Original") {
              studio.createNewDraft(from: session)
            }
            .buttonStyle(.borderedProminent)
            .help("Copy the original text into a new draft and keep this session in history.")
          }
          Text(session.originalText)
            .font(.system(size: 16))
            .lineSpacing(6)
            .textSelection(.enabled)
        }
        ForEach(session.sortedRewrites) { item in
          output(LocalizableKey.rewriteTitle.format(item.platformTitle), symbol: item.platformSymbol, text: item.plainOutput)
        }
        ForEach(session.sortedTranslations) { item in
          output(LocalizableKey.translationTitle.format(item.language.localizedName), symbol: "translate", text: item.output)
        }
        ForEach(session.sortedImages) { item in
          output(LocalizableKey.image.string, symbol: "photo", text: item.instruction)
          if let data = item.imageData {
            AnimatedImagePreview(data: data)
              .frame(height: 260)
              .contentShape(Rectangle())
              .contextMenu {
                Button {
                  studio.copyImageData(data)
                } label: {
                  Label(LocalizableKey.copyImage.string, systemImage: "doc.on.doc")
                }
              }
          }
        }
      }
      .padding(28)
    }
  }

  private func output(_ title: String, symbol: String, text: String) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Divider()
      Label(title, systemImage: symbol).font(.headline)
      if !text.isEmpty {
        Text(text).font(.system(size: 15)).lineSpacing(5).textSelection(.enabled)
      }
    }
  }
}
