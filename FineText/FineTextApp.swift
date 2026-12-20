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
  @State private var updater: AppUpdater
  @State private var detector = AIDetectorManager()
  /// Local MCP server for other apps; started at launch when enabled in Settings → MCP.
  @State private var mcp: MCPServer
  private let container: ModelContainer

  init() {
    DefaultsKey.register()
    AppAnalytics.configure()
    let args = ProcessInfo.processInfo.arguments
    let simulateFailure = args.contains("-FineTextSimulateStorageFailure")
    #if DEBUG
    let isDebugCapture = args.contains("-FineTextCaptureDir")
    let useTemporaryStore = isDebugCapture || args.contains("-FineTextUITesting")
    #else
    let useTemporaryStore = false
    #endif
    let persistence: StudioPersistence.ContainerResult
    if useTemporaryStore {
      let tempStore = FileManager.default.temporaryDirectory
        .appending(path: "finetext-capture-\(UUID().uuidString).store")
      persistence = StudioPersistence.makeContainer(url: tempStore)
    } else {
      persistence = StudioPersistence.makeContainer(simulatePersistentFailure: simulateFailure)
    }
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
    if let idx = args.firstIndex(of: "-FineTextDestination"),
       idx + 1 < args.count,
       let dest = StudioDestination(rawValue: args[idx + 1]) {
      studio.selectedDestination = dest
    }
    let updaterInstance = AppUpdater()
    _updater = State(initialValue: updaterInstance)
    _workspace = State(initialValue: workspace)
    _studio = State(initialValue: studio)
    _mcp = State(initialValue: MCPServer(tools: MCPTools(workspace: workspace)))
    #if DEBUG
    if isDebugCapture {
      let captureIndex = args.firstIndex(of: "-FineTextCaptureDir")!
      if captureIndex + 1 < args.count {
        let outDir = URL(fileURLWithPath: args[captureIndex + 1], isDirectory: true)
        AppDelegate.debugCapture = {
          Task { @MainActor in
            await DebugScreenshotRunner.captureAll(
              to: outDir,
              studio: studio,
              workspace: workspace,
              providers: providers,
              preferences: preferences,
              presets: presets,
              updater: updaterInstance,
              container: container
            )
          }
        }
      }
    }
    #endif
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
    Window("FineText", id: AppNavigation.workspaceID) {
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
    .defaultLaunchBehavior(.presented)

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

#if DEBUG
@MainActor enum DebugScreenshotRunner {
  static func captureAll(
    to outputDir: URL,
    studio: StudioController,
    workspace: Workspace,
    providers: ProviderStore,
    preferences: Preferences,
    presets: PresetStore,
    updater: AppUpdater,
    container: ModelContainer
  ) async {
    try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

    let root = StudioMainWindowView()
      .environment(studio)
      .environment(workspace)
      .environment(providers)
      .environment(preferences)
      .environment(presets)
      .environment(updater)
      .modelContainer(container)

    let hosting = NSHostingView(rootView: root)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "FineText"
    window.contentView = hosting
    window.center()
    window.makeKeyAndOrderFront(nil)

    let targets: [(StudioDestination, String)] = [
      (.newText, "01-new-text"),
      (.flows, "02-flow-editor"),
      (.composer, "03-composer"),
      (.published, "04-published"),
      (.insights, "05-insights"),
    ]
    let appearances: [(NSAppearance.Name, ColorScheme, String)] = [
      (.aqua, .light, "light"),
      (.darkAqua, .dark, "dark"),
    ]

    for (appearanceName, colorScheme, modeLabel) in appearances {
      let appearance = NSAppearance(named: appearanceName)
      NSApp.appearance = appearance
      let themedRoot = StudioMainWindowView()
        .environment(studio)
        .environment(workspace)
        .environment(providers)
        .environment(preferences)
        .environment(presets)
        .environment(updater)
        .modelContainer(container)
        .preferredColorScheme(colorScheme)
      let themedHosting = NSHostingView(rootView: themedRoot)
      themedHosting.appearance = appearance
      window.appearance = appearance
      window.contentView = themedHosting
      window.makeKeyAndOrderFront(nil)
      NSApp.activate()

      for (dest, slug) in targets {
        studio.selectedDestination = dest
        try? await Task.sleep(for: .milliseconds(600))
        studio.clearOverlay()
        try? await Task.sleep(for: .milliseconds(150))
        themedHosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let fileURL = outputDir.appending(path: "\(slug)-\(modeLabel).png")
        try? FileManager.default.removeItem(at: fileURL)

        // Prefer real WindowServer compositor capture so macOS 26 translucent sidebar renders faithfully.
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-l", String(window.windowNumber), "-x", fileURL.path]
        try? proc.run()
        proc.waitUntilExit()

        if !FileManager.default.fileExists(atPath: fileURL.path) {
          let viewToCapture = window.contentView?.superview ?? themedHosting
          if let rep = viewToCapture.bitmapImageRepForCachingDisplay(in: viewToCapture.bounds) {
            viewToCapture.cacheDisplay(in: viewToCapture.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
              try? png.write(to: fileURL)
            }
          }
        }
      }
    }
    exit(0)
  }
}
#endif
