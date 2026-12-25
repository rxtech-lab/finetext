import SwiftData
import SwiftUI

/// Beside the editor on iPad, and in a sheet above it on iPhone.
enum DraftPanel: String, Identifiable {
  case flow, assistant
  var id: String { rawValue }
}

/// iPad keeps the drafts, the editor and one panel side by side. iPhone opens the editor as its own page.
struct DraftsWorkspace: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(\.horizontalSizeClass) private var sizeClass
  @Query(filter: #Predicate<ContentDraft> { !$0.isArchived }, sort: \ContentDraft.updatedAt, order: .reverse)
  private var drafts: [ContentDraft]
  @Query(sort: \DraftFolder.name)
  private var folders: [DraftFolder]
  @State private var showsList = true
  @State private var width: CGFloat = 0
  @State private var folderSheet: MobileFolderSheetMode?
  private static let listWidth: CGFloat = 290
  private static let panelWidth: CGFloat = 350
  /// The columns around the editor give way before it gets narrower than this.
  private static let editorWidth: CGFloat = 380

  var body: some View {
    let draft = drafts.first { $0.id == studio.activeDraftID }
    Group {
      if sizeClass == .compact { pages(draft) } else { columns(draft) }
    }
    .onChange(of: sizeClass, initial: true) { studio.isCompact = sizeClass == .compact }
    .sheet(item: $folderSheet) { mode in
      MobileDraftFolderSheet(mode: mode)
    }
  }

  private func pages(_ draft: ContentDraft?) -> some View {
    @Bindable var studio = studio
    return DraftList(drafts: drafts, folders: folders, folderSheet: $folderSheet)
      .toolbar {
        ToolbarItemGroup(placement: .primaryAction) {
          addFolder
          newDraft
        }
      }
      .navigationDestination(isPresented: $studio.showsEditor) {
        if let draft { DraftEditorPage(draft: draft).id(draft.id) }
      }
  }

  private func columns(_ draft: ContentDraft?) -> some View {
    let panel = draft == nil ? nil : studio.panel
    let room = width - Self.editorWidth - (panel == nil ? 0 : Self.panelWidth)
    let listed = draft == nil || (showsList && (width == 0 || room >= Self.listWidth))
    return HStack(spacing: 0) {
      if listed {
        DraftList(drafts: drafts, folders: folders, folderSheet: $folderSheet).frame(width: Self.listWidth)
          .transition(.move(edge: .leading))
        Divider().ignoresSafeArea()
      }
      Group {
        if let draft {
          DraftEditorPage(draft: draft).id(draft.id)
        } else {
          ContentUnavailableView("Select a draft", systemImage: "doc.text", description: Text("Choose a draft from the list or start a new one."))
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      if let draft, let panel {
        Divider().ignoresSafeArea()
        Group {
          switch panel {
          case .flow: FlowPanel(draft: draft) { studio.panel = nil }
          case .assistant: AgentPanel { studio.panel = nil }
          }
        }
        .frame(width: Self.panelWidth)
        .transition(.move(edge: .trailing))
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .animation(.snappy, value: listed)
    .animation(.snappy, value: panel)
    .onChange(of: panel) {
      if panel != nil, width < Self.panelWidth + Self.editorWidth { studio.sidebar = .detailOnly }
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(removing: .title)
    .toolbar {
      ToolbarItemGroup(placement: .topBarLeading) {
        Button(listed ? "Hide Drafts" : "Show Drafts", systemImage: "list.bullet.rectangle") {
          Haptics.select()
          showsList = !listed
          guard showsList, room < Self.listWidth else { return }
          studio.panel = nil
          if width < Self.listWidth + Self.editorWidth { studio.sidebar = .detailOnly }
        }.disabled(draft == nil)
        addFolder
        newDraft
      }
    }
  }

  private var addFolder: some View {
    Button("Add Folder", systemImage: "folder.badge.plus") {
      Haptics.tap()
      folderSheet = .create()
    }
    .accessibilityIdentifier("drafts.addFolder")
  }

  private var newDraft: some View {
    Button("New Draft", systemImage: "square.and.pencil") {
      Haptics.tap()
      studio.createDraft()
    }.keyboardShortcut("n")
  }
}

private enum MobileFolderSheetMode: Identifiable {
  case create(movingDraft: ContentDraft? = nil)
  case rename(DraftFolder)

  var id: String {
    switch self {
    case .create(let draft): "create-\(draft?.id.uuidString ?? "none")"
    case .rename(let folder): "rename-\(folder.id.uuidString)"
    }
  }
}

private enum MobileDropTarget: Equatable {
  case folder(UUID)
  case ungrouped
}

private struct DraftList: View {
  @Environment(MobileStudio.self) private var studio
  let drafts: [ContentDraft]
  let folders: [DraftFolder]
  @Binding var folderSheet: MobileFolderSheetMode?
  @State private var search = ""
  @State private var deleting: ContentDraft?
  @State private var deletingFolder: DraftFolder?
  @State private var collapsedFolderIDs: Set<UUID> = []
  @State private var activeDropTargets: [String: MobileDropTarget] = [:]

  private var isSearching: Bool {
    !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private var highlightedDropTarget: MobileDropTarget? {
    activeDropTargets.values.first
  }

  var body: some View {
    let grouped = DraftGrouping.group(drafts: drafts, folders: folders, query: search)
    let hasFolders = !folders.isEmpty

    List {
      if hasFolders {
        ForEach(grouped.folders) { group in
          let expanded = isSearching || !collapsedFolderIDs.contains(group.folder.id)
          folderRow(group, expanded: expanded)
          if expanded {
            if group.drafts.isEmpty {
              emptyFolderRow(group.folder)
            } else {
              ForEach(group.drafts) { draft in
                draftRow(draft, indented: true, dropFolder: group.folder)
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
              draftRow(draft, indented: false, dropFolder: nil)
            }
          }
        }
      } else {
        ForEach(grouped.ungrouped) { draft in
          draftRow(draft, indented: false, dropFolder: nil)
        }
      }
    }
    .listStyle(.plain)
    .safeAreaInset(edge: .top, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Search drafts", text: $search).autocorrectionDisabled().submitLabel(.search)
        if !search.isEmpty {
          Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
            .labelStyle(.iconOnly).foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 12).frame(height: 40)
      .background(.fill.tertiary, in: Capsule())
      .padding(.horizontal, 14).padding(.vertical, 8)
      .background(Color(uiColor: .systemBackground), ignoresSafeAreaEdges: [])
    }
    .overlay {
      if drafts.isEmpty && folders.isEmpty {
        ContentUnavailableView {
          Label("No drafts yet", systemImage: "square.and.pencil")
        } description: { Text("Write once and prepare a post for each platform.") }
        actions: { Button("New Draft") { studio.createDraft() }.buttonStyle(.borderedProminent) }
      } else if !grouped.hasVisibleItems && isSearching {
        ContentUnavailableView.search(text: search)
      }
    }
    .confirmationDialog("Delete “\(deleting?.displayTitle ?? "")”?",
                        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
      Button("Delete Draft", role: .destructive) {
        if let deleting { studio.deleteDraft(deleting) }
        deleting = nil
      }
    } message: { Text("Its version history is deleted too. Existing posts are kept.") }
    .confirmationDialog("Delete “\(deletingFolder?.displayName ?? "")”?",
                        isPresented: Binding(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }), titleVisibility: .visible) {
      Button("Delete Folder", role: .destructive) {
        if let folder = deletingFolder {
          collapsedFolderIDs.remove(folder.id)
          studio.deleteDraftFolder(folder)
        }
        deletingFolder = nil
      }
    } message: { Text("Drafts inside this folder will be moved to Ungrouped and won’t be deleted.") }
  }

  private func folderRow(_ group: DraftFolderGroup, expanded: Bool) -> some View {
    let folder = group.folder
    let targeted = highlightedDropTarget == .folder(folder.id)
    let zone = "folder-header-\(folder.id.uuidString)"

    return Button {
      Haptics.select()
      withAnimation(.snappy(duration: 0.2)) {
        if collapsedFolderIDs.contains(folder.id) {
          collapsedFolderIDs.remove(folder.id)
        } else {
          collapsedFolderIDs.insert(folder.id)
        }
      }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "chevron.right")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(expanded ? 90 : 0))
          .frame(width: 14)
        Image(systemName: targeted ? "folder.fill" : "folder")
          .foregroundStyle(targeted ? Color.accentColor : .secondary)
        Text(folder.displayName)
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
        Spacer(minLength: 4)
        Text("\(group.drafts.count)")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      .padding(.vertical, 6)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("folder." + folder.displayName)
    .listRowSeparator(.hidden)
    .listRowBackground(dropBackground(isTargeted: targeted))
    .swipeActions {
      Button("Delete", systemImage: "trash", role: .destructive) {
        Haptics.tap()
        deletingFolder = folder
      }.tint(.red)
      Button("Rename", systemImage: "pencil") {
        Haptics.tap()
        folderSheet = .rename(folder)
      }.tint(.accentColor)
    }
    .contextMenu {
      Button("New Draft in Folder", systemImage: "square.and.pencil") {
        Haptics.tap()
        collapsedFolderIDs.remove(folder.id)
        studio.createDraft(in: folder)
      }
      Button("Rename Folder…", systemImage: "pencil") {
        Haptics.tap()
        folderSheet = .rename(folder)
      }
      Divider()
      Button("Delete Folder…", systemImage: "trash", role: .destructive) {
        Haptics.tap()
        deletingFolder = folder
      }
    }
    .dropDestination(for: String.self) { items, _ in
      handleDrop(items, into: folder)
    } isTargeted: { isTargeted in
      setDropZone(zone, target: .folder(folder.id), isTargeted: isTargeted)
    }
  }

  private func emptyFolderRow(_ folder: DraftFolder) -> some View {
    let targeted = highlightedDropTarget == .folder(folder.id)
    let zone = "folder-empty-\(folder.id.uuidString)"

    return Text("Drag a draft here")
      .font(.caption)
      .foregroundStyle(targeted ? Color.accentColor : .secondary)
      .padding(.leading, 22)
      .padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .listRowSeparator(.hidden)
      .listRowBackground(dropBackground(isTargeted: targeted))
      .dropDestination(for: String.self) { items, _ in
        handleDrop(items, into: folder)
      } isTargeted: { isTargeted in
        setDropZone(zone, target: .folder(folder.id), isTargeted: isTargeted)
      }
  }

  private func ungroupedHeaderRow(count: Int) -> some View {
    let targeted = highlightedDropTarget == .ungrouped
    let zone = "ungrouped-header"

    return HStack(spacing: 8) {
      Image(systemName: "tray")
        .foregroundStyle(targeted ? Color.accentColor : .secondary)
      Text("Ungrouped")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(targeted ? Color.accentColor : .secondary)
      Spacer(minLength: 4)
      Text("\(count)")
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
    }
    .padding(.top, 6)
    .padding(.bottom, 2)
    .contentShape(Rectangle())
    .listRowSeparator(.hidden)
    .listRowBackground(dropBackground(isTargeted: targeted))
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
      .padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .listRowSeparator(.hidden)
      .listRowBackground(dropBackground(isTargeted: targeted))
      .dropDestination(for: String.self) { items, _ in
        handleDrop(items, into: nil)
      } isTargeted: { isTargeted in
        setDropZone(zone, target: .ungrouped, isTargeted: isTargeted)
      }
  }

  private func draftRow(_ draft: ContentDraft, indented: Bool, dropFolder: DraftFolder?) -> some View {
    let selected = !studio.isCompact && draft.id == studio.activeDraftID
    let target: MobileDropTarget = dropFolder.map { .folder($0.id) } ?? .ungrouped
    let zone = "draft-row-\(draft.id.uuidString)"

    return Button {
      Haptics.select()
      studio.editDraft(draft)
    } label: {
      DraftRow(draft: draft)
        .padding(.leading, indented ? 18 : 0)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("draft." + draft.displayTitle)
    .listRowSeparator(.hidden)
    .listRowBackground(RoundedRectangle(cornerRadius: 12).fill(.tint.opacity(selected ? 0.13 : 0)).padding(.horizontal, 8))
    .draggable(DraftDragPayload.encode(draft.id)) {
      Label(draft.displayTitle, systemImage: "doc.text")
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
    .dropDestination(for: String.self) { items, _ in
      handleDrop(items, into: dropFolder)
    } isTargeted: { isTargeted in
      setDropZone(zone, target: target, isTargeted: isTargeted)
    }
    .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { deleting = draft }.tint(.red) }
    .contextMenu {
      Menu("Move to Folder", systemImage: "folder") {
        ForEach(DraftGrouping.sortedFolders(folders)) { folder in
          Button {
            Haptics.select()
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
          if !folders.isEmpty { Divider() }
          Button("Remove from Folder", systemImage: "folder.badge.minus") {
            Haptics.select()
            studio.moveDraft(draft, to: nil)
          }
        }
        if !folders.isEmpty || draft.folderID != nil { Divider() }
        Button("New Folder…", systemImage: "folder.badge.plus") {
          Haptics.tap()
          folderSheet = .create(movingDraft: draft)
        }
      }
      ShareLink(item: draft.exportMarkdown())
      Button("Delete Draft…", systemImage: "trash", role: .destructive) { deleting = draft }
    }
  }

  private func dropBackground(isTargeted: Bool) -> some View {
    RoundedRectangle(cornerRadius: 12)
      .fill(isTargeted ? Color.accentColor.opacity(0.14) : Color.clear)
      .overlay {
        if isTargeted {
          RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Color.accentColor, lineWidth: 1.5)
        }
      }
      .padding(.horizontal, 8)
  }

  private func setDropZone(_ zone: String, target: MobileDropTarget, isTargeted: Bool) {
    let previous = highlightedDropTarget
    if isTargeted {
      activeDropTargets[zone] = target
    } else {
      activeDropTargets.removeValue(forKey: zone)
    }
    if isTargeted, previous != target {
      Haptics.select()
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

private struct MobileDraftFolderSheet: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let mode: MobileFolderSheetMode
  @State private var name: String
  @FocusState private var focused: Bool

  init(mode: MobileFolderSheetMode) {
    self.mode = mode
    switch mode {
    case .create: _name = State(initialValue: "")
    case .rename(let folder): _name = State(initialValue: folder.name)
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

  private var canSave: Bool {
    !DraftFolder.normalizedName(name).isEmpty
  }

  var body: some View {
    EditorSheet(title: title, action: actionTitle, disabled: !canSave, save: submit) {
      Section {
        TextField("Folder name", text: $name)
          .focused($focused)
          .submitLabel(.done)
          .onSubmit { submit() }
      } footer: {
        Text("Group related drafts together. Drag drafts onto a folder to organize them.")
      }
    }
    .onAppear { focused = true }
  }

  private func submit() {
    guard canSave else { return }
    switch mode {
    case .create(let draft):
      guard let folder = studio.createDraftFolder(name: name) else { return }
      if let draft { studio.moveDraft(draft, to: folder) }
      dismiss()
    case .rename(let folder):
      guard studio.renameDraftFolder(folder, to: name) else { return }
      dismiss()
    }
  }
}

private struct DraftRow: View {
  let draft: ContentDraft

  var body: some View {
    let preview = draft.plainText.split(whereSeparator: \.isNewline).joined(separator: " ")
    VStack(alignment: .leading, spacing: 5) {
      Text(draft.displayTitle).font(.headline).lineLimit(1)
      Text(preview.isEmpty ? "No text yet" : preview).font(.subheadline).lineLimit(2).foregroundStyle(.secondary)
      HStack(spacing: 8) {
        Text(draft.updatedAt, format: .relative(presentation: .named))
        Spacer(minLength: 0)
        ForEach(draft.enabledPlatforms.prefix(5)) { platform in
          Image(systemName: platform.symbolName).accessibilityLabel(platform.displayName)
        }
      }.font(.caption).foregroundStyle(.secondary)
    }
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }
}
