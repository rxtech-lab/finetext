import AppKit
import Sparkle
import SwiftData
import SwiftUI

@main struct FineTextApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @State private var providers: ProviderStore
  @State private var preferences: Preferences
  @State private var presets: PresetStore
  @State private var workspace: Workspace
  @State private var studio: StudioController
  @State private var gemma = TranslationModelManager()
  @State private var updater = AppUpdater()
  @State private var detector = AIDetectorManager()
  /// Local MCP server for other apps; started at launch when enabled in Settings → MCP.
  @State private var mcp: MCPServer
  private let container: ModelContainer

  init() {
    DefaultsKey.register()
    AppAnalytics.configure()
    let simulateFailure = ProcessInfo.processInfo.arguments.contains("-FineTextSimulateStorageFailure")
    let persistence = StudioPersistence.makeContainer(simulatePersistentFailure: simulateFailure)
    let container = persistence.container
    let providers = ProviderStore()
    let preferences = Preferences()
    let presets = PresetStore()
    presets.startAutoRefresh()
    self.container = container
    _providers = State(initialValue: providers)
    _preferences = State(initialValue: preferences)
    _presets = State(initialValue: presets)
    let workspace = Workspace(container: container, providers: providers, preferences: preferences, presets: presets)
    let studio = StudioController(container: container, storageHealth: persistence.health, workspace: workspace)
    // Optional launch argument for deterministic UI screenshots in testing/verification
    if let idx = ProcessInfo.processInfo.arguments.firstIndex(of: "-FineTextDestination"),
       idx + 1 < ProcessInfo.processInfo.arguments.count,
       let dest = StudioDestination(rawValue: ProcessInfo.processInfo.arguments[idx + 1]) {
      studio.selectedDestination = dest
    }
    _workspace = State(initialValue: workspace)
    _studio = State(initialValue: studio)
    _mcp = State(initialValue: MCPServer(tools: MCPTools(workspace: workspace)))
  }

  private var forcedColorScheme: ColorScheme? {
    let args = ProcessInfo.processInfo.arguments
    guard let idx = args.firstIndex(of: "-FineTextAppearance"), idx + 1 < args.count else { return nil }
    switch args[idx + 1].lowercased() {
    case "light": return .light
    case "dark": return .dark
    default: return nil
    }
  }

  var body: some Scene {
    Window("FineText", id: "workspace") {
      StudioMainWindowView()
        .environment(studio)
        .environment(workspace)
        .environment(providers)
        .environment(preferences)
        .environment(presets)
        .environment(updater)
        .modelContainer(container)
        .preferredColorScheme(forcedColorScheme)
    }
    .defaultSize(width: 1260, height: 820)
    .windowResizability(.contentMinSize)

    MenuBarExtra {
      MenuContentView()
        .environment(studio)
        .environment(workspace)
        .environment(providers)
        .environment(preferences)
        .environment(presets)
        .environment(updater)
        .modelContainer(container)
    } label: {
      DeepLinkMenuLabel(workspace: workspace, studio: studio)
    }
    .menuBarExtraStyle(.window)

    Settings {
      SettingsView()
        .environment(providers)
        .environment(providers.local)
        .environment(preferences)
        .environment(presets)
        .environment(gemma)
        .environment(detector)
        .environment(updater)
        .environment(mcp)
    }
  }
}

/// Sparkle updater. Only started when the build carries a public EdDSA key (CI release builds).
@MainActor @Observable final class AppUpdater {
  private let controller: SPUStandardUpdaterController
  let isConfigured: Bool

  init() {
    let key = (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? "").trimmed
    isConfigured = !key.isEmpty && !key.hasPrefix("$(")
    controller = SPUStandardUpdaterController(startingUpdater: isConfigured, updaterDelegate: nil, userDriverDelegate: nil)
  }

  var automaticallyChecks: Bool {
    get { access(keyPath: \.automaticallyChecks); return controller.updater.automaticallyChecksForUpdates }
    set { withMutation(keyPath: \.automaticallyChecks) { controller.updater.automaticallyChecksForUpdates = newValue } }
  }

  func checkForUpdates() {
    NSApp.activate()
    controller.checkForUpdates(nil)
  }

  static var versionString: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "0"
    let build = info?["CFBundleVersion"] as? String ?? "0"
    return "\(version) (\(build))"
  }
}
