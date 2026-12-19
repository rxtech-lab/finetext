import AppKit
import SwiftUI

/// FineText's primary resizable macOS desktop workspace window using a native translucent sidebar
/// and destination-specific center + inspector panes.
struct StudioMainWindowView: View {
  @Environment(StudioController.self) private var studio
  @Environment(Workspace.self) private var workspace
  @Environment(\.openSettings) private var openSettings
  @State private var columnVisibility: NavigationSplitViewVisibility = .all

  var body: some View {
    @Bindable var studio = studio

    NavigationSplitView(columnVisibility: $columnVisibility) {
      sidebar
        .navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 260)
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
    .toolbar {
      ToolbarItem(placement: .navigation) {
        HStack(spacing: 6) {
          Image(systemName: "wand.and.sparkles")
            .foregroundStyle(Color.accentColor)
          Text(studio.selectedDestination.title)
            .font(.headline)
        }
      }
      ToolbarItemGroup(placement: .primaryAction) {
        storageBadge
        if studio.selectedDestination != .composer, !studio.compositions(for: studio.activeRun?.id).isEmpty {
          Button {
            studio.selectedDestination = .composer
          } label: {
            Label("Composer", systemImage: "paperplane")
          }
          .help("Open platform publishing composer")
        }
        Button {
          NSApp.activate()
          openSettings()
        } label: {
          Label("Settings", systemImage: "gearshape")
        }
        .help("Open FineText Settings")
      }
    }
    .overlay(alignment: .bottom) {
      if let overlay = studio.actionOverlay {
        ActionStatusOverlayView(overlay: overlay)
          .padding(.bottom, 18)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.snappy(duration: 0.22), value: studio.actionOverlay?.id)
    .alert(
      "Film Studio is required",
      isPresented: Binding(
        get: { studio.missingFilmStudioAlertBranch != nil },
        set: { if !$0 { studio.missingFilmStudioAlertBranch = nil } }
      )
    ) {
      Button("Download Film Studio") {
        NSWorkspace.shared.open(FilmStudioClient.downloadURL)
        studio.missingFilmStudioAlertBranch = nil
      }
      Button("Check Again") {
        studio.missingFilmStudioAlertBranch = nil
        if studio.filmStudio.isInstalled {
          studio.showOverlay("Film Studio detected", symbol: "checkmark.circle")
        } else {
          studio.showOverlay("Film Studio not found in Applications", symbol: "exclamationmark.triangle", isError: true)
        }
      }
      Button("Import Existing Video") {
        studio.missingFilmStudioAlertBranch = nil
        studio.importMediaFile()
      }
      Button("Continue Later", role: .cancel) {
        studio.missingFilmStudioAlertBranch = nil
      }
    } message: {
      let branch = studio.missingFilmStudioAlertBranch ?? "Media"
      Text("Your \(branch) branch needs Film Studio to generate media. Your independent text branches can still be prepared.")
    }
    .frame(minWidth: 1020, minHeight: 680)
  }

  private var sidebar: some View {
    @Bindable var studio = studio
    return VStack(spacing: 0) {
      List(selection: $studio.selectedDestination) {
        Section("Workspace") {
          ForEach(StudioDestination.primarySidebarItems) { item in
            NavigationLink(value: item) {
              HStack {
                Label(item.title, systemImage: item.symbolName)
                Spacer()
                if let badge = sidebarBadge(for: item) {
                  Text(badge)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                }
              }
            }
          }
          NavigationLink(value: StudioDestination.composer) {
            HStack {
              Label("Composer", systemImage: StudioDestination.composer.symbolName)
              Spacer()
              let count = studio.compositions(for: studio.activeRun?.id).count
              if count > 0 {
                Text("\(count)")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
                  .padding(.horizontal, 6)
                  .padding(.vertical, 1)
                  .background(.quaternary, in: Capsule())
              }
            }
          }
        }
      }
      .listStyle(.sidebar)

      Divider()

      // Bottom-pinned Accounts destination (matching Section 2 sidebar mockup)
      List(selection: $studio.selectedDestination) {
        NavigationLink(value: StudioDestination.accounts) {
          HStack {
            Label("Accounts", systemImage: StudioDestination.accounts.symbolName)
            Spacer()
            let attention = studio.accounts.filter { $0.publishingPermission == .expired || $0.analyticsPermission == .expired }.count
            if attention > 0 {
              Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
            }
          }
        }
      }
      .listStyle(.sidebar)
      .frame(height: 52)
    }
  }

  private func sidebarBadge(for item: StudioDestination) -> String? {
    switch item {
    case .drafts:
      let count = studio.drafts.count + studio.legacySessions.count
      return count > 0 ? "\(count)" : nil
    case .flows:
      return "\(studio.activeWorkflows.count)"
    case .mediaLibrary:
      return studio.mediaAssets.isEmpty ? nil : "\(studio.mediaAssets.count)"
    case .published:
      return studio.publishedPosts.isEmpty ? nil : "\(studio.publishedPosts.count)"
    default:
      return nil
    }
  }

  @ViewBuilder
  private var destinationContent: some View {
    switch studio.selectedDestination {
    case .newText:
      NewTextView()
    case .drafts:
      DraftsView()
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

  private var storageBadge: some View {
    HStack(spacing: 5) {
      Image(systemName: studio.storageHealth.isPersistent ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
        .foregroundStyle(studio.storageHealth.isPersistent ? .green : .orange)
        .font(.caption)
      Text(studio.storageHealth.statusLabel)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 4)
    .background(.quaternary.opacity(0.6), in: Capsule())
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
      Button("Try Again") {
        studio.retryPersistentStorage()
      }
      .buttonStyle(.borderedProminent)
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
