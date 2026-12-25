import AppKit
import SwiftUI

@MainActor @Observable final class AppNavigation {
  static let shared = AppNavigation()
  static let workspaceID = "main"
  static let agentWindowID = "agent"
  static let videoAgentWindowID = "video-agent"
  struct Request {
    let id = UUID()
    /// A Dock reopen has no new destination. Keep the current workspace selection.
    let destination: DeepLink?
  }
  var request: Request?
  var browseHuggingFace = false
  /// The welcome tour or feature cards, opened at launch or from either menu.
  var intro: IntroSheet?
}

/// Receives URLs even on cold launch, before a Settings or menu view exists.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  #if DEBUG
  static var debugCapture: (() -> Void)?
  #endif

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate()
    #if DEBUG
    if let debugCapture = Self.debugCapture {
      Self.debugCapture = nil
      debugCapture()
      return
    }
    #endif
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    for url in urls {
      guard let destination = DeepLink(url: url) else { continue }
      AppNavigation.shared.request = .init(destination: destination)
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    AppNavigation.shared.request = .init(destination: nil)
    return false
  }
}

/// The menu label stays mounted when the menu and Settings are closed.
struct DeepLinkMenuLabel: View {
  let workspace: Workspace
  let studio: StudioController
  @Environment(\.openSettings) private var openSettings
  @Environment(\.openWindow) private var openWindow
  @State private var navigation = AppNavigation.shared

  var body: some View {
    Image(systemName: "wand.and.sparkles")
      .onChange(of: navigation.request?.id, initial: true) { _, _ in
        guard let request = navigation.request else { return }
        navigation.request = nil
        switch request.destination {
        case nil:
          openWindow(id: AppNavigation.workspaceID)
        case .rewrite:
          workspace.route = nil
          workspace.tab = .rewrite
          studio.selectedDestination = .drafts
          openWindow(id: AppNavigation.workspaceID)
        case .agent:
          openWindow(id: AppNavigation.agentWindowID)
        case .studio(let raw):
          if let dest = StudioDestination(rawValue: raw) {
            studio.selectedDestination = dest
          }
          openWindow(id: AppNavigation.workspaceID)
        case .generation(let id, let draftID):
          studio.openGeneration(id, draftID: draftID)
          openWindow(id: AppNavigation.workspaceID)
        case .settings(let tab):
          showSettings(tab)
        case .huggingFace:
          navigation.browseHuggingFace = true
          showSettings(.local)
        }
        NSApp.activate()
      }
  }

  private func showSettings(_ tab: SettingsTab) {
    DefaultsKey.store.set(tab.rawValue, forKey: DefaultsKey.settingsTab)
    openSettings()
  }
}
