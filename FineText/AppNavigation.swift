import AppKit
import SwiftUI

@MainActor @Observable final class AppNavigation {
  static let shared = AppNavigation()
  struct Request {
    let id = UUID()
    let destination: DeepLink
  }
  var request: Request?
  var browseHuggingFace = false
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
    // Ensure the main workspace window opens cleanly on launch even if macOS window restoration had it closed.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
      let hasMainWindow = NSApp.windows.contains { $0.isVisible && $0.level == .normal && $0.frame.width >= 600 }
      if !hasMainWindow {
        let dest = Self.launchDestinationRaw()
        AppNavigation.shared.request = .init(destination: .studio(dest))
      }
    }
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    for url in urls {
      guard let destination = DeepLink(url: url) else { continue }
      AppNavigation.shared.request = .init(destination: destination)
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      AppNavigation.shared.request = .init(destination: .studio("newText"))
    }
    return true
  }

  private static func launchDestinationRaw() -> String {
    let args = ProcessInfo.processInfo.arguments
    if let idx = args.firstIndex(of: "-FineTextDestination"), idx + 1 < args.count {
      return args[idx + 1]
    }
    return "newText"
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
        case .rewrite:
          workspace.route = nil
          workspace.tab = .rewrite
          studio.selectedDestination = .newText
          openWindow(id: "main")
        case .studio(let raw):
          if let dest = StudioDestination(rawValue: raw) {
            studio.selectedDestination = dest
          }
          openWindow(id: "main")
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
    UserDefaults.standard.set(tab.rawValue, forKey: DefaultsKey.settingsTab)
    openSettings()
  }
}
