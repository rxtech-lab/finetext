import AppKit
import SwiftUI

/// FineText's primary resizable macOS desktop workspace window using a native translucent sidebar
/// and destination-specific center + inspector panes.
struct StudioMainWindowView: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.openSettings) private var openSettings
  @State private var columnVisibility: NavigationSplitViewVisibility = .all
  @State private var showFilmCLI = false

  var body: some View {
    @Bindable var studio = studio
    NavigationSplitView(columnVisibility: $columnVisibility) {
      sidebar
        .navigationSplitViewColumnWidth(min: 205, ideal: 224, max: 270)
    } detail: {
      VStack(spacing: 0) {
        if !studio.storageHealth.isPersistent {
          TemporarySessionBanner()
          Divider()
        }
        destinationContent
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .navigationSplitViewStyle(.balanced)
    .navigationTitle(studio.selectedDestination.title)
    .toolbar {
      if [.flows, .mediaLibrary, .composer, .published, .insights].contains(studio.selectedDestination) {
        ToolbarItem(placement: .automatic) { Spacer() }
      }
      if let run = studio.executingRun {
        ToolbarItem(placement: .primaryAction) {
          Button("Stop Flow", systemImage: "stop.fill", role: .destructive) {
            studio.stopFlow()
          }
          .labelStyle(.iconOnly)
          .disabled(studio.isStoppingFlow)
          .help("Stop \(run.workflowName). Submitted external jobs may continue.")
        }
      }
      if studio.selectedDestination != .published && studio.selectedDestination != .blog {
        AgentAndDraftToolbar()
      }
    }
    .overlay(alignment: .bottom) {
      if let overlay = studio.actionOverlay {
        ActionStatusOverlayView(overlay: overlay)
          .allowsHitTesting(false)
          .padding(.bottom, 18)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.snappy(duration: 0.22), value: studio.actionOverlay?.id)
    .sheet(item: $studio.rerunRequest) { WorkflowRerunSheet(request: $0) }
    .sheet(isPresented: $showFilmCLI) {
      FilmStudioCLISheet()
    }
    .alert(
      studio.filmStudioFailure?.step ?? "Film Studio",
      isPresented: Binding(
        get: { studio.filmStudioFailure != nil },
        set: { if !$0 { studio.filmStudioFailure = nil } }
      ),
      presenting: studio.filmStudioFailure
    ) { failure in
      switch failure.error.recovery {
      case .install:
        Button("Install Film Studio CLI…") { showFilmCLI = true }
        Button("Import Existing Video") { studio.importMediaFile() }
      case .connection:
        Button("Manage Film Studio CLI…") { showFilmCLI = true }
      case .account:
        Button("Flowcy Settings…") {
          DefaultsKey.store.set(SettingsTab.flowcy.rawValue, forKey: DefaultsKey.settingsTab)
          openSettings()
        }
      case .selectFilm:
        Button("Show Movies Folder") { NSWorkspace.shared.open(FilmStudioClient.projectDirectory) }
      case .inspectStep:
        EmptyView()
      }
      if failure.error.recovery == .connection {
        Button("Check Again") {
          Task { await studio.checkFilmStudioConnection(for: failure.step) }
        }
      }
      Button("Close", role: .cancel) {}
    } message: { failure in
      Text(failure.error.localizedDescription)
    }
    .frame(minWidth: 1020, minHeight: 680)
  }

  private var sidebar: some View {
    @Bindable var studio = studio
    return List(selection: $studio.selectedDestination) {
      Section("Workspace") {
        sidebarItem(.insights)
        sidebarItem(.drafts, count: studio.drafts.count)
        sidebarItem(.flows, count: studio.activeWorkflows.count)
        sidebarItem(.mediaLibrary, count: studio.libraryAssets.count)
      }
      Section("Publishing") {
        sidebarItem(.composer, count: studio.compositions(for: studio.activeRun?.id).count)
        sidebarItem(.published, count: studio.analyticsPosts.count)
        sidebarItem(.blog)
        HStack {
          sidebarItem(.accounts)
          if studio.accounts.contains(where: { $0.publishingPermission == .expired || $0.analyticsPermission == .expired }) {
            Spacer()
            Image(systemName: "exclamationmark.circle.fill")
              .foregroundStyle(.orange)
              .help("An account needs attention")
          }
        }
        .tag(StudioDestination.accounts)
      }
      Section(LocalizableKey.quickEdit.string) {
        sidebarItem(.menuBarHistory)
      }
    }
    .listStyle(.sidebar)
    .safeAreaInset(edge: .bottom) {
      HStack {
        storageBadge
        Spacer()
        Button {
          NSApp.activate()
          openSettings()
        } label: {
          Label(LocalizableKey.settings.string, systemImage: "gearshape")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .help("Open FineText Settings")
      }
      .padding(16)
    }
  }

  private func sidebarItem(_ destination: StudioDestination, count: Int = 0) -> some View {
    Label(destination.title, systemImage: destination.symbolName)
      .badge(count)
      .tag(destination)
  }

  @ViewBuilder
  private var destinationContent: some View {
    switch studio.selectedDestination {
    case .drafts:
      DraftsView()
    case .menuBarHistory:
      MenuBarHistoryView()
    case .flows:
      FlowsView().modifier(DraftPickerToolbar(scope: .flow))
    case .mediaLibrary:
      MediaLibraryView().modifier(DraftPickerToolbar(scope: .media))
    case .composer:
      ComposerView().modifier(DraftPickerToolbar(scope: .composer))
    case .published:
      PublishedDashboardView().modifier(DraftPickerToolbar(scope: .analytics))
    case .insights:
      InsightsView().modifier(DraftPickerToolbar(scope: .analytics))
    case .blog:
      FlowcyBlogView()
    case .accounts:
      AccountsView()
    }
  }

  @ViewBuilder private var storageBadge: some View {
    if FineTextSession.current != .normal {
      Label("Demo session", systemImage: "rectangle.dashed")
        .font(.caption)
        .foregroundStyle(.secondary)
        .help("This session is separate from your saved workspace. Changes won’t carry over.")
    } else {
      storageHealthBadge
    }
  }

  private var storageHealthBadge: some View {
    let sync = CloudSync.shared, persistent = studio.storageHealth.isPersistent
    return HStack(spacing: 5) {
      Image(systemName: persistent ? sync.symbolName : "exclamationmark.triangle.fill")
        .foregroundStyle(persistent && !sync.hasFailed ? .green : .orange)
        .font(.caption)
      Text(persistent ? sync.title : studio.storageHealth.statusLabel)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .help(persistent ? sync.detail : "Temporary in-memory session.")
  }
}

struct AgentAndDraftToolbar: ToolbarContent {
  @Environment(StudioController.self) private var studio
  @Environment(\.openWindow) private var openWindow

  var body: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      Button {
        openWindow(id: AppNavigation.agentWindowID)
      } label: {
        Label("Agent", systemImage: "sparkles")
      }
      .labelStyle(.iconOnly)
      .keyboardShortcut("a", modifiers: [.command, .shift])
      .help("Open the dedicated FineText Agent window (⇧⌘A)")
    }
    ToolbarItem(placement: .primaryAction) {
      Button {
        studio.createNewDraft()
      } label: {
        Label("New Draft", systemImage: "plus")
      }
      .labelStyle(.iconOnly)
      .keyboardShortcut("n", modifiers: .command)
      .help("Start a new draft in the editor")
    }
  }
}

private struct DraftPickerToolbar: ViewModifier {
  enum Scope { case flow, composer, media, analytics }

  @Environment(StudioController.self) private var studio
  @State private var showDraftPicker = false
  let scope: Scope

  private var currentDraft: ContentDraft? {
    switch scope {
    case .flow, .composer: studio.activeDraft
    case .media: studio.mediaDraft
    case .analytics: studio.analyticsDraft
    }
  }

  private var allowsAll: Bool { scope == .analytics || scope == .media }

  func body(content: Content) -> some View {
    content
      .toolbar(removing: .title)
      .toolbar {
        ToolbarItem(placement: .navigation) { draftPickerButton }
      }
      .sheet(isPresented: $showDraftPicker) {
        NavigationStack {
          DraftPickerSheet(currentID: currentDraft?.id, allowsAll: allowsAll) { draft in
            switch scope {
            case .flow:
              if let draft { studio.selectFlowDraft(draft) }
            case .composer:
              if let draft { studio.selectComposerDraft(draft) }
            case .media:
              studio.mediaDraft = draft
            case .analytics:
              studio.analyticsDraft = draft
            }
          }
        }
        .frame(width: 540, height: 460)
      }
  }

  private var draftPickerButton: some View {
    let title = currentDraft?.displayTitle ?? (allowsAll ? "All Drafts" : "No drafts")
    return Button {
      showDraftPicker = true
    } label: {
      HStack(spacing: 7) {
        Image(systemName: "magnifyingglass")
        Text(title)
          .lineLimit(1)
          .frame(maxWidth: 190, alignment: .leading)
        Image(systemName: "chevron.down")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
      }
    }
    .disabled(studio.drafts.isEmpty || (!allowsAll && studio.isExecutingFlow))
    .help(studio.drafts.isEmpty ? "Create a draft to get started" : "Choose draft · \(title)")
    .accessibilityLabel(scope == .flow ? "Flow draft" : "Choose draft")
    .accessibilityValue(title)
  }
}

private struct DraftPickerSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let currentID: UUID?
  let allowsAll: Bool
  let onSelect: (ContentDraft?) -> Void
  @State private var searchText = ""

  private var isLocked: Bool { !allowsAll && studio.isExecutingFlow }

  var body: some View {
    let query = searchText.trimmed
    let drafts = query.isEmpty ? studio.drafts : studio.drafts.filter {
      $0.displayTitle.localizedStandardContains(query) || $0.originalText.localizedStandardContains(query)
    }

    VStack(spacing: 0) {
      LibraryColumn(prompt: "Search drafts", searchText: $searchText) {
        List {
          if allowsAll && query.isEmpty {
            row(nil)
          }
          ForEach(drafts) { draft in
            row(draft)
          }
        }
        .disabled(isLocked)
        .overlay {
          if drafts.isEmpty { ContentUnavailableView.search(text: query) }
        }
      }
      .onSubmit {
        if let draft = drafts.first { choose(draft) }
      }
      Divider()
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding()
    }
    .frame(maxHeight: .infinity)
    .navigationTitle("Choose Draft")
  }

  private func row(_ draft: ContentDraft?) -> some View {
    let selected = draft?.id == currentID
    return Button {
      choose(draft)
    } label: {
      HStack(spacing: 12) {
        if let draft {
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
              Text(draft.displayTitle).font(.headline)
              if let folder = studio.folder(for: draft) {
                Label(folder.displayName, systemImage: "folder")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
            let preview = draft.plainText.trimmed
            Text(preview.isEmpty ? "Empty draft" : preview)
              .foregroundStyle(.secondary)
          }
          .lineLimit(1)
          Spacer()
          Text(draft.updatedAt, format: .relative(presentation: .named))
            .font(.caption)
            .foregroundStyle(.secondary)
        } else {
          Label("All Drafts", systemImage: "tray.full").font(.headline)
          Spacer()
        }
        Image(systemName: "checkmark")
          .foregroundStyle(.tint)
          .opacity(selected ? 1 : 0)
          .accessibilityHidden(true)
      }
      .padding(.vertical, 6)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func choose(_ draft: ContentDraft?) {
    guard !isLocked else { return }
    onSelect(draft)
    dismiss()
  }
}

struct TemporarySessionBanner: View {
  @Environment(StudioController.self) private var studio

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
      VStack(alignment: .leading, spacing: 2) {
        Text("Temporary session")
          .font(.subheadline.weight(.semibold))
        Text("Changes will be lost when FineText closes. Paid generation and direct publishing are paused until local storage is available.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      if let draft = studio.activeDraft {
        Button("Export Draft") {
          studio.exportDraft(draft)
        }
        .buttonStyle(.bordered)
      }
      if FineTextSession.current == .normal {
        Button("Try Again") {
          studio.retryPersistentStorage()
        }
        .buttonStyle(.borderedProminent)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(Color.orange.opacity(0.12))
  }
}

struct ActionStatusOverlayView: View {
  let overlay: ActionStatusOverlay

  var body: some View {
    HStack(spacing: 10) {
      if overlay.isWorking {
        ProgressView()
          .controlSize(.small)
      } else {
        Image(systemName: overlay.symbol)
          .foregroundStyle(overlay.isError ? .red : .accentColor)
      }
      Text(overlay.message)
        .font(.callout.weight(.medium))
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.regularMaterial, in: Capsule())
    .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.75))
    .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
  }
}
