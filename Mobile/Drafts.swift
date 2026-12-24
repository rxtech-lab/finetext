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
  @State private var showsList = true
  @State private var width: CGFloat = 0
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
  }

  private func pages(_ draft: ContentDraft?) -> some View {
    @Bindable var studio = studio
    return DraftList(drafts: drafts)
      .toolbar { newDraft }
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
        DraftList(drafts: drafts).frame(width: Self.listWidth)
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
        newDraft
      }
    }
  }

  private var newDraft: some View {
    Button("New Draft", systemImage: "square.and.pencil") { studio.createDraft() }.keyboardShortcut("n")
  }
}

private struct DraftList: View {
  @Environment(MobileStudio.self) private var studio
  let drafts: [ContentDraft]
  @State private var search = ""
  @State private var deleting: ContentDraft?

  var body: some View {
    let matches = drafts.filter {
      search.isEmpty || $0.displayTitle.localizedStandardContains(search) || $0.originalText.localizedStandardContains(search)
    }
    List(matches) { draft in
      let selected = !studio.isCompact && draft.id == studio.activeDraftID
      Button {
        Haptics.select()
        studio.editDraft(draft)
      } label: { DraftRow(draft: draft) }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("draft." + draft.displayTitle)
        .listRowSeparator(.hidden)
        .listRowBackground(RoundedRectangle(cornerRadius: 12).fill(.tint.opacity(selected ? 0.13 : 0)).padding(.horizontal, 8))
        .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { deleting = draft }.tint(.red) }
        .contextMenu {
          ShareLink(item: draft.exportMarkdown())
          Button("Delete Draft…", systemImage: "trash", role: .destructive) { deleting = draft }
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
      if drafts.isEmpty {
        ContentUnavailableView {
          Label("No drafts yet", systemImage: "square.and.pencil")
        } description: { Text("Write once and prepare a post for each platform.") }
        actions: { Button("New Draft") { studio.createDraft() }.buttonStyle(.borderedProminent) }
      } else if matches.isEmpty { ContentUnavailableView.search(text: search) }
    }
    .confirmationDialog("Delete “\(deleting?.displayTitle ?? "")”?",
                        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
      Button("Delete Draft", role: .destructive) {
        if let deleting { studio.deleteDraft(deleting) }
        deleting = nil
      }
    } message: { Text("Its version history is deleted too. Existing posts are kept.") }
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
