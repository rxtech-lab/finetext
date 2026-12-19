import SwiftUI

/// Lists studio drafts (with resume/review actions for interrupted runs) AND legacy FineText menu-bar history sessions.
struct DraftsView: View {
  @Environment(StudioController.self) private var studio
  @State private var searchText = ""
  @State private var selectedDraftID: UUID?
  @State private var pendingDeleteDraft: ContentDraft?

  private var filteredDrafts: [ContentDraft] {
    let q = searchText.trimmed.lowercased()
    guard !q.isEmpty else { return studio.drafts }
    return studio.drafts.filter {
      $0.displayTitle.lowercased().contains(q) || $0.originalText.lowercased().contains(q)
    }
  }

  private var selectedDraft: ContentDraft? {
    if let id = selectedDraftID { return studio.drafts.first { $0.id == id } }
    return filteredDrafts.first
  }

  var body: some View {
    HSplitView {
      VStack(spacing: 0) {
        HStack {
          Image(systemName: "magnifyingglass")
            .foregroundStyle(.secondary)
          TextField("Search drafts & history", text: $searchText)
            .textFieldStyle(.plain)
          Spacer()
          Button {
            _ = studio.createNewDraft()
          } label: {
            Label("New Draft", systemImage: "plus")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }
        .padding(12)
        Divider()

        List(selection: $selectedDraftID) {
          Section("Studio Drafts (\(filteredDrafts.count))") {
            ForEach(filteredDrafts) { draft in
              let run = draft.latestRunID.flatMap { id in studio.runs.first { $0.id == id } }
              VStack(alignment: .leading, spacing: 4) {
                HStack {
                  Text(draft.displayTitle)
                    .font(.headline)
                    .lineLimit(1)
                  Spacer()
                  if let run {
                    Text(run.status.displayName)
                      .font(.caption2.weight(.semibold))
                      .padding(.horizontal, 6)
                      .padding(.vertical, 2)
                      .background(statusColor(run.status).opacity(0.15), in: Capsule())
                      .foregroundStyle(statusColor(run.status))
                  }
                }
                Text(draft.originalText.trimmed.isEmpty ? "Empty draft" : draft.originalText)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
                HStack(spacing: 8) {
                  Text(draft.updatedAt.formatted(date: .abbreviated, time: .shortened))
                  Text("·")
                  Text(draft.enabledPlatforms.map(\.displayName).joined(separator: ", "))
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
              }
              .padding(.vertical, 4)
              .tag(draft.id)
              .contextMenu {
                Button("Open in New Text") {
                  studio.activeDraft = draft
                  studio.selectedWorkflowID = draft.selectedWorkflowID
                  studio.selectedDestination = .newText
                }
                Button("Export Markdown…") { studio.exportDraft(draft) }
                Divider()
                Button("Delete Draft", role: .destructive) { pendingDeleteDraft = draft }
              }
            }
          }

          if !studio.legacySessions.isEmpty {
            Section("Menu Bar Refinement History (\(studio.legacySessions.count))") {
              ForEach(studio.legacySessions) { session in
                HStack {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(session.title)
                      .font(.subheadline.weight(.medium))
                      .lineLimit(1)
                    Text("\(session.rewrites.count) rewrites · \(session.translations.count) translations · \(session.images.count) images")
                      .font(.caption2)
                      .foregroundStyle(.secondary)
                  }
                  Spacer()
                  Button("Open as Draft") {
                    studio.importLegacySessionAsDraft(session)
                  }
                  .buttonStyle(.bordered)
                  .controlSize(.small)
                }
                .padding(.vertical, 2)
              }
            }
          }
        }
        .listStyle(.inset)
      }
      .frame(minWidth: 320, idealWidth: 360, maxWidth: 440)

      detailPane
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
  private var detailPane: some View {
    if let draft = selectedDraft {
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
            Button("Edit in New Text") {
              studio.activeDraft = draft
              studio.selectedWorkflowID = draft.selectedWorkflowID
              studio.activeRun = run
              studio.selectedDestination = .newText
            }
            .buttonStyle(.borderedProminent)
            Button("Export") {
              studio.exportDraft(draft)
            }
            .buttonStyle(.bordered)
            Button(role: .destructive) {
              pendingDeleteDraft = draft
            } label: {
              Image(systemName: "trash")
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
                if run.status == .interrupted || run.status == .paused || run.status == .failed {
                  Button {
                    studio.activeDraft = draft
                    studio.activeRun = run
                    Task { await studio.resumeRun(run) }
                  } label: {
                    Label("Resume Flow", systemImage: "play.fill")
                  }
                  .buttonStyle(.borderedProminent)
                }
                Button("Review Results") {
                  studio.activeDraft = draft
                  studio.activeRun = run
                  studio.selectedDestination = .composer
                }
                .buttonStyle(.bordered)

                Button("Inspect Flow Run") {
                  studio.activeDraft = draft
                  studio.activeRun = run
                  studio.selectedDestination = .flows
                }
                .buttonStyle(.bordered)
              }
            }
            .padding(14)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
          }

          VStack(alignment: .leading, spacing: 8) {
            Text("ORIGINAL TEXT")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
            Text(draft.originalText.trimmed.isEmpty ? "No content yet." : draft.originalText)
              .font(.body)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(14)
              .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
              .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.6)))
          }
        }
        .padding(24)
      }
    } else {
      ContentUnavailableView("Select a Draft", systemImage: "doc.text", description: Text("Choose a draft or legacy session from the list, or start a new text."))
    }
  }

  private func statusColor(_ status: WorkflowRunStatus) -> Color {
    switch status {
    case .completed: .green
    case .running: .blue
    case .interrupted, .needsReview, .paused: .orange
    case .failed: .red
    case .idle: .secondary
    }
  }
}
