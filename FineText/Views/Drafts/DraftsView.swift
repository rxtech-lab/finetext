import SwiftData
import SwiftUI

/// Shared list column for the two libraries. Each owns its search and selection.
struct LibraryColumn<Trailing: View, Content: View>: View {
  let prompt: String
  @Binding var searchText: String
  @ViewBuilder let trailing: Trailing
  @ViewBuilder let content: Content

  init(
    prompt: String,
    searchText: Binding<String>,
    @ViewBuilder trailing: () -> Trailing,
    @ViewBuilder content: () -> Content
  ) {
    self.prompt = prompt
    _searchText = searchText
    self.trailing = trailing()
    self.content = content()
  }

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
        trailing
      }
      .padding(14)
      Divider()
      content
        .listStyle(.inset)
    }
    .frame(maxHeight: .infinity)
  }
}

extension LibraryColumn where Trailing == EmptyView {
  init(
    prompt: String,
    searchText: Binding<String>,
    @ViewBuilder content: () -> Content
  ) {
    self.init(prompt: prompt, searchText: searchText, trailing: { EmptyView() }, content: content)
  }
}

private enum DraftFolderSheetMode: Identifiable {
  case create(movingDraft: ContentDraft? = nil)
  case rename(DraftFolder)

  var id: String {
    switch self {
    case .create(let draft): "create-\(draft?.id.uuidString ?? "none")"
    case .rename(let folder): "rename-\(folder.id.uuidString)"
    }
  }
}

private enum DraftDropTarget: Equatable {
  case folder(UUID)
  case ungrouped
}

struct DraftsView: View {
  @Environment(StudioController.self) private var studio
  @State private var searchText = ""
  @State private var pendingDeleteDraft: ContentDraft?
  @State private var pendingDeleteFolder: DraftFolder?
  @State private var folderSheet: DraftFolderSheetMode?
  @State private var collapsedFolderIDs: Set<UUID> = []
  @State private var activeDropTargets: [String: DraftDropTarget] = [:]
  @SceneStorage("drafts.showList") private var showList = true
  @SceneStorage("drafts.showInspector") private var showInspector = true
  @State private var fitsBothPanels = false

  private let listWidth: CGFloat = 256
  private var inspectorVisible: Bool {
    showInspector && (fitsBothPanels || !showList) && studio.activeDraft != nil
  }

  private var grouping: DraftGrouping {
    DraftGrouping.group(drafts: studio.drafts, folders: studio.draftFolders, query: searchText)
  }

  private var isSearching: Bool {
    !searchText.trimmed.isEmpty
  }

  private var highlightedDropTarget: DraftDropTarget? {
    activeDropTargets.values.first
  }

  private var selection: Binding<UUID?> {
    Binding(
      get: { studio.activeDraft?.id },
      set: { id in
        // Filtering the list must never close or replace the draft being edited.
        guard let id, let draft = studio.drafts.first(where: { $0.id == id }) else { return }
        studio.selectDraft(draft)
      }
    )
  }

  var body: some View {
    HStack(spacing: 0) {
      if showList {
        draftList.frame(width: listWidth)
        Divider()
      }

      if let draft = studio.activeDraft {
        NewTextView(draft: draft, showInspector: inspectorVisible) { pendingDeleteDraft = draft }
          .id(draft.id)
      } else {
        ContentUnavailableView {
          Label("No Drafts", systemImage: "doc.on.doc")
        } description: {
          Text("Start a draft to write or paste your text.")
        } actions: {
          Button("New Draft") { studio.createNewDraft() }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onGeometryChange(for: Bool.self) { geometry in
      // Leave space for the editor controls and both dividers.
      geometry.size.width >= listWidth + NewTextView.inspectorWidth + 440 + 2
    } action: { fitsBothPanels = $0 }
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        Button("Draft List", systemImage: "list.bullet.rectangle") {
          if !fitsBothPanels { showInspector = false }
          showList.toggle()
        }
        .help(showList ? "Hide draft list" : "Show draft list")
        .accessibilityValue(showList ? "Shown" : "Hidden")

        Button("Flow Inspector", systemImage: "sidebar.right") {
          let show = !inspectorVisible
          if show && !fitsBothPanels { showList = false }
          showInspector = show
        }
        .help(inspectorVisible ? "Hide flow inspector" : "Show flow inspector")
        .accessibilityValue(inspectorVisible ? "Shown" : "Hidden")
        .disabled(studio.activeDraft == nil)
      }
    }
    .onChange(of: studio.activeDraft?.id) { _, id in
      guard let id else { return }
      if !searchText.isEmpty,
         !grouping.ungrouped.contains(where: { $0.id == id }),
         !grouping.folders.contains(where: { $0.drafts.contains(where: { $0.id == id }) }) {
        searchText = ""
      }
      if let folderID = studio.activeDraft?.folderID {
        collapsedFolderIDs.remove(folderID)
      }
    }
    .sheet(item: $folderSheet) { mode in
      DraftFolderSheet(mode: mode) { folder in
        collapsedFolderIDs.remove(folder.id)
      }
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
    .confirmationDialog(
      "Delete “\(pendingDeleteFolder?.displayName ?? "")”?",
      isPresented: Binding(
        get: { pendingDeleteFolder != nil },
        set: { if !$0 { pendingDeleteFolder = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Delete Folder", role: .destructive) {
        if let folder = pendingDeleteFolder {
          collapsedFolderIDs.remove(folder.id)
          studio.deleteDraftFolder(folder)
        }
        pendingDeleteFolder = nil
      }
    } message: {
      Text("Drafts inside this folder will be moved to Ungrouped and won’t be deleted.")
    }
  }

  private var draftList: some View {
    let grouped = grouping
    let hasFolders = !studio.draftFolders.isEmpty

    return LibraryColumn(prompt: "Search drafts", searchText: $searchText) {
      Button {
        folderSheet = .create()
      } label: {
        Label("Add Folder", systemImage: "folder.badge.plus")
      }
      .buttonStyle(.borderless)
      .labelStyle(.iconOnly)
      .help("Add folder")
      .accessibilityIdentifier("drafts.addFolder")
    } content: {
      List(selection: selection) {
        if hasFolders {
          ForEach(grouped.folders) { group in
            let expanded = isSearching || !collapsedFolderIDs.contains(group.folder.id)
            folderHeaderRow(group, expanded: expanded)
            if expanded {
              if group.drafts.isEmpty {
                emptyFolderRow(group.folder)
              } else {
                ForEach(group.drafts) { draft in
                  draftRow(draft, dropFolder: group.folder)
                }
              }
            }
          }

          if !grouped.ungrouped.isEmpty || !isSearching {
            ungroupedHeaderRow(count: grouped.ungrouped.count)
            if grouped.ungrouped.isEmpty {
              emptyUngroupedRow
            } else {
              ForEach(grouped.ungrouped) { draft in
                draftRow(draft, dropFolder: nil)
              }
            }
          }
        } else {
          ForEach(grouped.ungrouped) { draft in
            draftRow(draft, dropFolder: nil)
          }
        }
      }
      .overlay {
        if !grouped.hasVisibleItems && isSearching {
          ContentUnavailableView.search(text: searchText)
        }
      }
    }
  }

  private func folderHeaderRow(_ group: DraftFolderGroup, expanded: Bool) -> some View {
    let folder = group.folder
    let targeted = highlightedDropTarget == .folder(folder.id)
    let zone = "folder-header-\(folder.id.uuidString)"

    return Button {
      withAnimation(.snappy(duration: 0.18)) {
        if collapsedFolderIDs.contains(folder.id) {
          collapsedFolderIDs.remove(folder.id)
        } else {
          collapsedFolderIDs.insert(folder.id)
        }
      }
    } label: {
      sectionHeader(
        folder.displayName,
        symbol: targeted ? "folder.fill" : "folder",
        count: group.drafts.count,
        targeted: targeted,
        expanded: expanded
      )
    }
    .buttonStyle(.plain)
    .selectionDisabled(true)
    .draftListRow(top: 12)
    .accessibilityIdentifier("folder." + folder.displayName)
    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    .dropDestination(for: String.self) { items, _ in
      handleDrop(items, into: folder)
    } isTargeted: { isTargeted in
      setDropZone(zone, target: .folder(folder.id), isTargeted: isTargeted)
    }
    .contextMenu {
      Button("New Draft in Folder", systemImage: "square.and.pencil") {
        collapsedFolderIDs.remove(folder.id)
        studio.createNewDraft(folderID: folder.id)
      }
      Button("Rename Folder…", systemImage: "pencil") {
        folderSheet = .rename(folder)
      }
      Divider()
      Button("Delete Folder", systemImage: "trash", role: .destructive) {
        pendingDeleteFolder = folder
      }
    }
  }

  private func emptyFolderRow(_ folder: DraftFolder) -> some View {
    let targeted = highlightedDropTarget == .folder(folder.id)
    let zone = "folder-empty-\(folder.id.uuidString)"

    return Text("Drag a draft here")
      .font(.caption)
      .foregroundStyle(targeted ? Color.accentColor : .secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, DraftListMetrics.rowPadding)
      .padding(.vertical, 6)
      .background(dropHighlight(isTargeted: targeted))
      .contentShape(Rectangle())
      .selectionDisabled(true)
      .draftListRow()
      .dropDestination(for: String.self) { items, _ in
        handleDrop(items, into: folder)
      } isTargeted: { isTargeted in
        setDropZone(zone, target: .folder(folder.id), isTargeted: isTargeted)
      }
  }

  private func ungroupedHeaderRow(count: Int) -> some View {
    let targeted = highlightedDropTarget == .ungrouped
    let zone = "ungrouped-header"

    return sectionHeader("Ungrouped", symbol: "tray", count: count, targeted: targeted)
      .selectionDisabled(true)
      .draftListRow(top: 12)
      .dropDestination(for: String.self) { items, _ in
        handleDrop(items, into: nil)
      } isTargeted: { isTargeted in
        setDropZone(zone, target: .ungrouped, isTargeted: isTargeted)
      }
  }

  private var emptyUngroupedRow: some View {
    let targeted = highlightedDropTarget == .ungrouped
    let zone = "ungrouped-empty"

    return Text("Drag here to remove from folder")
      .font(.caption)
      .foregroundStyle(targeted ? Color.accentColor : .secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, DraftListMetrics.rowPadding)
      .padding(.vertical, 6)
      .background(dropHighlight(isTargeted: targeted))
      .contentShape(Rectangle())
      .selectionDisabled(true)
      .draftListRow()
      .dropDestination(for: String.self) { items, _ in
        handleDrop(items, into: nil)
      } isTargeted: { isTargeted in
        setDropZone(zone, target: .ungrouped, isTargeted: isTargeted)
      }
  }

  private func draftRow(_ draft: ContentDraft, dropFolder: DraftFolder?) -> some View {
    let target: DraftDropTarget = dropFolder.map { .folder($0.id) } ?? .ungrouped
    let zone = "draft-row-\(draft.id.uuidString)"

    return DraftListRow(
      draft: draft,
      status: studio.runs.first { $0.id == draft.latestRunID }?.status
    )
    .draftListRow()
    .tag(draft.id)
    .draggable(DraftDragPayload.encode(draft.id)) {
      Label(draft.displayTitle, systemImage: "doc.text")
        .font(.callout.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
    .dropDestination(for: String.self) { items, _ in
      handleDrop(items, into: dropFolder)
    } isTargeted: { isTargeted in
      setDropZone(zone, target: target, isTargeted: isTargeted)
    }
    .contextMenu {
      Menu("Move to Folder", systemImage: "folder") {
        ForEach(studio.draftFolders) { folder in
          Button {
            collapsedFolderIDs.remove(folder.id)
            studio.moveDraft(draft, to: folder)
          } label: {
            if draft.folderID == folder.id {
              Label(folder.displayName, systemImage: "checkmark")
            } else {
              Text(folder.displayName)
            }
          }
        }
        if draft.folderID != nil {
          if !studio.draftFolders.isEmpty { Divider() }
          Button("Remove from Folder", systemImage: "folder.badge.minus") {
            studio.moveDraft(draft, to: nil)
          }
        }
        if !studio.draftFolders.isEmpty || draft.folderID != nil { Divider() }
        Button("New Folder…", systemImage: "folder.badge.plus") {
          folderSheet = .create(movingDraft: draft)
        }
      }
      Button("Export Markdown…") { studio.exportDraft(draft) }
      Divider()
      Button("Delete Draft", role: .destructive) { pendingDeleteDraft = draft }
    }
  }

  /// `expanded` is nil for sections that can't be collapsed.
  private func sectionHeader(
    _ title: String, symbol: String, count: Int, targeted: Bool, expanded: Bool? = nil
  ) -> some View {
    HStack(spacing: 6) {
      Image(systemName: symbol)
      Text(title).lineLimit(1)
      if let expanded {
        Image(systemName: "chevron.right")
          .font(.caption2.weight(.semibold))
          .rotationEffect(.degrees(expanded ? 90 : 0))
          .accessibilityHidden(true)
      }
      Spacer(minLength: 4)
      Text("\(count)")
        .fontWeight(.regular)
        .monospacedDigit()
    }
    .font(.subheadline.weight(.semibold))
    .foregroundStyle(targeted ? Color.accentColor : .secondary)
    .padding(.horizontal, DraftListMetrics.rowPadding)
    .padding(.vertical, 4)
    .background(dropHighlight(isTargeted: targeted))
    .contentShape(Rectangle())
  }

  private func dropHighlight(isTargeted: Bool) -> some View {
    RoundedRectangle(cornerRadius: 8)
      .fill(isTargeted ? Color.accentColor.opacity(0.14) : Color.clear)
      .overlay {
        if isTargeted {
          RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.accentColor, lineWidth: 1.5)
        }
      }
  }

  private func setDropZone(_ zone: String, target: DraftDropTarget, isTargeted: Bool) {
    if isTargeted {
      activeDropTargets[zone] = target
    } else {
      activeDropTargets.removeValue(forKey: zone)
    }
  }

  private func handleDrop(_ items: [String], into folder: DraftFolder?) -> Bool {
    activeDropTargets.removeAll()
    let ids = DraftDragPayload.draftIDs(from: items)
    guard !ids.isEmpty else { return false }
    if let folder { collapsedFolderIDs.remove(folder.id) }
    return studio.moveDrafts(withIDs: ids, to: folder)
  }
}

private enum DraftListMetrics {
  /// Shared by headers, hints and drafts so the whole list keeps one left edge.
  static let rowPadding: CGFloat = 6
}

private extension View {
  /// Lists on macOS apply a top inset to both edges, so extra space above is padding.
  func draftListRow(top: CGFloat = 0) -> some View {
    padding(.top, top)
      .listRowSeparator(.hidden)
      .listRowInsets(EdgeInsets())
  }
}

private struct DraftListRow: View {
  @Environment(\.backgroundProminence) private var backgroundProminence
  let draft: ContentDraft
  let status: WorkflowRunStatus?

  var body: some View {
    let text = draft.plainText.trimmed
    let title = draft.displayTitle
    let preview = Self.preview(of: text, title: title)

    VStack(alignment: .leading, spacing: 3) {
      Text(title)
        .fontWeight(.semibold)
        .lineLimit(1)
      if !preview.isEmpty {
        Text(preview)
          .font(.callout)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
      HStack(spacing: 4) {
        Text(draft.updatedAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
        if text.isEmpty {
          Text("· Empty")
        }
        Spacer(minLength: 4)
        if let status { statusBadge(status) }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .padding(.top, 1)
    }
    .padding(.horizontal, DraftListMetrics.rowPadding)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .help(title)
  }

  /// Finished runs stay quiet. Anything that needs attention keeps its name.
  @ViewBuilder
  private func statusBadge(_ status: WorkflowRunStatus) -> some View {
    if status == .completed || status == .idle {
      Label(status.displayName, systemImage: symbol(for: status))
        .labelStyle(.iconOnly)
        .help(status.displayName)
    } else {
      HStack(spacing: 3) {
        Image(systemName: symbol(for: status)).accessibilityHidden(true)
        Text(status.displayName)
      }
      .fontWeight(.medium)
      .foregroundStyle(backgroundProminence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(color(for: status)))
      .fixedSize()
    }
  }

  /// One flowing excerpt, without repeating a first line already shown as the title.
  private static func preview(of text: String, title: String) -> String {
    var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    if let first = lines.first, first == title || String(first.prefix(64)) == title {
      lines.removeFirst()
    }
    return lines.filter { !$0.isEmpty }.joined(separator: " ")
  }

  private func symbol(for status: WorkflowRunStatus) -> String {
    switch status {
    case .idle: "circle"
    case .running: "arrow.triangle.2.circlepath"
    case .paused: "pause.circle.fill"
    case .stopped: "stop.circle.fill"
    case .needsReview: "eye.circle.fill"
    case .completed: "checkmark.circle"
    case .interrupted: "exclamationmark.circle.fill"
    case .failed: "xmark.circle.fill"
    }
  }

  private func color(for status: WorkflowRunStatus) -> Color {
    switch status {
    case .completed: .green
    case .running: .blue
    case .interrupted, .needsReview, .paused, .stopped: .orange
    case .failed: .red
    case .idle: .secondary
    }
  }
}

private struct DraftFolderSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let mode: DraftFolderSheetMode
  let onSaved: (DraftFolder) -> Void

  @State private var name: String
  @FocusState private var nameFocused: Bool

  init(mode: DraftFolderSheetMode, onSaved: @escaping (DraftFolder) -> Void) {
    self.mode = mode
    self.onSaved = onSaved
    switch mode {
    case .create:
      _name = State(initialValue: "")
    case .rename(let folder):
      _name = State(initialValue: folder.name)
    }
  }

  private var title: String {
    switch mode {
    case .create: "New Folder"
    case .rename: "Rename Folder"
    }
  }

  private var actionTitle: String {
    switch mode {
    case .create: "Create"
    case .rename: "Save"
    }
  }

  private var canSubmit: Bool {
    !DraftFolder.normalizedName(name).isEmpty
  }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 16) {
        Text("Group related drafts together. You can drag drafts into or out of a folder anytime.")
          .font(.callout)
          .foregroundStyle(.secondary)

        TextField("Folder name", text: $name)
          .textFieldStyle(.roundedBorder)
          .focused($nameFocused)
          .onSubmit { submit() }

        Spacer(minLength: 0)

        Divider()

        HStack {
          Spacer()
          Button("Cancel") { dismiss() }
            .keyboardShortcut(.cancelAction)
          Button(actionTitle) { submit() }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!canSubmit)
        }
      }
      .padding(20)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .navigationTitle(title)
    }
    .frame(width: 400, height: 210)
    .onAppear { nameFocused = true }
  }

  private func submit() {
    guard canSubmit else { return }
    switch mode {
    case .create(let draft):
      guard let folder = studio.createDraftFolder(name: name) else { return }
      if let draft { studio.moveDraft(draft, to: folder) }
      onSaved(folder)
      dismiss()
    case .rename(let folder):
      guard studio.renameDraftFolder(folder, to: name) else { return }
      onSaved(folder)
      dismiss()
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
