import SwiftUI

@MainActor @Observable
final class FilmStudioInstallation {
  static let shared = FilmStudioInstallation()
  private(set) var cli = FilmStudioCLI.current
  private(set) var installed = false
  private init() { installed = cli.installed }
  private(set) var version: String?
  private(set) var available: String?
  private(set) var progress: String?
  private(set) var status: Toast?
  var error: String?

  func refresh() {
    guard progress == nil else { return }
    let current = FilmStudioCLI.current
    installed = current.installed
    if !installed || current.bundle != cli.bundle { version = nil; available = nil }
    cli = current
  }

  enum Action: String {
    case version = "Reading CLI version…"
    case install = "Finding the latest Film Studio CLI…"
    case check = "Checking for updates…"
    case update = "Updating Film Studio CLI…"
    case uninstall = "Uninstalling Film Studio CLI…"
  }

  func run(_ action: Action, target: FilmStudioCLI? = nil) {
    guard progress == nil else { return }
    status = nil
    progress = action.rawValue
    let cli = target ?? self.cli
    Task {
      defer {
        progress = nil
        refresh()
      }
      do {
        let message: String
        switch action {
        case .version:
          version = try await cli.version()
          if available == version { available = nil }
          return
        case .install:
          version = try await cli.install { message in
            Task { @MainActor in
              if self.progress != nil { self.progress = message }
            }
          }
          message = "Film Studio CLI installed"
        case .uninstall:
          try await cli.uninstall()
          message = "Film Studio CLI uninstalled"
        case .check, .update:
          let result = try await cli.update(checkOnly: action == .check)
          version = try await cli.version()
          available = result.updateAvailable ? result.latestVersion : nil
          if action == .update, let version, version == result.latestVersion {
            message = "Film Studio CLI updated to \(version)"
          } else {
            message = available == nil ? "Film Studio CLI is up to date" : "An update is available"
          }
        }
        let toast = Toast(message: message, symbol: "checkmark.circle")
        status = toast
        Task {
          try? await Task.sleep(for: .seconds(3))
          if status == toast { status = nil }
        }
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}

struct FilmStudioInstallButton: View {
  var manage = false
  @State private var showing = false
  private let installation = FilmStudioInstallation.shared

  var body: some View {
    Group {
      if manage || showing || !installation.installed {
        Button(installation.installed ? "Manage Film Studio CLI…" : "Install Film Studio CLI…",
               systemImage: installation.installed ? "terminal" : "arrow.down.circle") {
          showing = true
        }
        .sheet(isPresented: $showing) { FilmStudioCLISheet() }
      }
    }
    .onAppear { installation.refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      installation.refresh()
    }
  }
}

struct FilmStudioCLISheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var pendingRemoval: FilmStudioCLI?
  private let installation = FilmStudioInstallation.shared

  var body: some View {
    @Bindable var installation = installation
    NavigationStack {
      Form {
        Section {
          LabeledContent("Version", value: installation.installed ? installation.version ?? "Installed" : "Not installed")
          if let available = installation.available {
            LabeledContent("Available update", value: available)
          }
          LabeledContent("Location") {
            Text((installation.cli.bundle.path as NSString).abbreviatingWithTildeInPath)
              .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
          }
        } header: {
          Label("Film Studio CLI", systemImage: "terminal")
        } footer: {
          Text("Generate media and render projects without opening the editor. Local renders run on this Mac. Cloud generation uses your Flowcy account and credits.")
        }
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay(alignment: .bottom) {
        if let progress = installation.progress {
          StatusOverlay(Toast(message: progress, symbol: "arrow.down.circle"), progress: true)
        } else if let status = installation.status {
          StatusOverlay(status)
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        VStack(spacing: 0) {
          Divider()
          HStack {
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            if installation.installed {
              Button("Uninstall…", role: .destructive) { pendingRemoval = installation.cli }
            }
            if !installation.installed {
              Button("Download and Install") { installation.run(.install) }.keyboardShortcut(.defaultAction)
            } else if let version = installation.available {
              Button("Update to \(version)") { installation.run(.update) }.keyboardShortcut(.defaultAction)
            } else {
              Button("Check for Updates") { installation.run(.check) }.keyboardShortcut(.defaultAction)
            }
          }
          .padding()
          .disabled(installation.progress != nil)
        }
      }
      .navigationTitle("Film Studio")
    }
    .frame(width: 500, height: 380)
    .interactiveDismissDisabled(installation.progress != nil)
    .onAppear {
      installation.refresh()
      if installation.installed { installation.run(.version) }
    }
    .confirmationDialog("Uninstall Film Studio CLI?", isPresented: Binding(
      get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
    ), titleVisibility: .visible, presenting: pendingRemoval) { cli in
      Button("Uninstall", role: .destructive) { installation.run(.uninstall, target: cli) }
      Button("Cancel", role: .cancel) {}
    } message: { cli in
      Text("This moves \(cli.bundle.path) and any matching command-line shortcut to the Trash. Your projects, media, and Film Studio editor will stay in place.")
    }
    .alert("Film Studio CLI", isPresented: Binding(get: { installation.error != nil },
      set: { if !$0 { installation.error = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(installation.error ?? "") }
  }
}
