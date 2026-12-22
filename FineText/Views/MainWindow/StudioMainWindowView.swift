import AppKit
import SwiftUI

/// FineText's primary resizable macOS desktop workspace window using a native translucent sidebar
/// and destination-specific center + inspector panes.
struct StudioMainWindowView: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.openSettings) private var openSettings
  @Environment(\.openWindow) private var openWindow
  @State private var columnVisibility: NavigationSplitViewVisibility = .all
  @State private var showFilmCLI = false

  var body: some View {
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
      if studio.selectedDestination == .flows {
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
    .overlay(alignment: .bottom) {
      if let overlay = studio.actionOverlay {
        ActionStatusOverlayView(overlay: overlay)
          .allowsHitTesting(false)
          .padding(.bottom, 18)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.snappy(duration: 0.22), value: studio.actionOverlay?.id)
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
        sidebarItem(.drafts, count: studio.drafts.count)
        sidebarItem(.flows, count: studio.activeWorkflows.count)
        sidebarItem(.mediaLibrary, count: studio.mediaAssets.count)
      }
      Section("Publishing") {
        sidebarItem(.composer, count: studio.compositions(for: studio.activeRun?.id).count)
        sidebarItem(.published, count: studio.publishedPosts.count)
        sidebarItem(.insights)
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
      FlowsView()
    case .mediaLibrary:
      MediaLibraryView()
    case .composer:
      ComposerView()
    case .published:
      PublishedDashboardView()
    case .insights:
      InsightsView()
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
    HStack(spacing: 5) {
      Image(systemName: studio.storageHealth.isPersistent ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        .foregroundStyle(studio.storageHealth.isPersistent ? .green : .orange)
        .font(.caption)
      Text(studio.storageHealth.statusLabel)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .help(studio.storageHealth.isPersistent ? "All drafts, flows, and analytics snapshots are saved locally." : "Temporary in-memory session.")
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
