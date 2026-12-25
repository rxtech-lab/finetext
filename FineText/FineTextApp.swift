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
  @State private var agentChat: StudioAgentChat
  @State private var videoChats: VideoAgentChats
  @State private var gemma = TranslationModelManager()
  @State private var updater: AppUpdater
  @State private var detector = AIDetectorManager()
  @State private var navigation = AppNavigation.shared
  /// Local MCP server for other apps; started at launch when enabled in Settings → MCP.
  @State private var mcp: MCPServer
  private let container: ModelContainer

  init() {
    #if DEBUG
    // Runs before any workspace opens.
    if ProcessInfo.processInfo.arguments.contains("-FineTextInitializeCloudSchema") {
      do {
        try CloudSync.initializeSchema()
        print("CloudKit schema created")
        exit(0)
      } catch {
        print("CloudKit schema failed: \(error)")
        exit(1)
      }
    }
    #endif
    DefaultsKey.register()
    let session = FineTextSession.current
    if session == .normal { AppAnalytics.configure() }
    let args = ProcessInfo.processInfo.arguments
    if session == .normal {
      AppNavigation.shared.intro = .atLaunch(store: DefaultsKey.store)
    } else if args.contains("-FineTextWelcome") {
      AppNavigation.shared.intro = .welcome
    } else if args.contains("-FineTextWhatsNew") {
      AppNavigation.shared.intro = .whatsNew(WhatsNewFeature.all)
    }
    let persistence = StudioPersistence.openWorkspace(for: session)
    let container = persistence.container
    let providers = ProviderStore()
    let preferences = Preferences()
    let presets = PresetStore()
    if session == .normal { presets.startAutoRefresh() }
    self.container = container
    _providers = State(initialValue: providers)
    _preferences = State(initialValue: preferences)
    _presets = State(initialValue: presets)
    let workspace = Workspace(container: container, providers: providers, preferences: preferences, presets: presets)
    let studio = StudioController(container: container, storageHealth: persistence.health, workspace: workspace)
    if persistence.syncs { CloudSync.shared.start(context: container.mainContext) { studio.reloadAll() } }
    GenerationNotifier.shared.start { id, draftID in
      AppNavigation.shared.request = .init(destination: .generation(id: id, draftID: draftID))
    }
    let agentChat = StudioAgentChat(studio: studio, providers: providers)
    // Optional launch argument for deterministic UI screenshots in testing/verification
    if let idx = args.firstIndex(of: "-FineTextDestination"),
       idx + 1 < args.count,
       let dest = StudioDestination(rawValue: args[idx + 1] == "newText" ? "drafts" : args[idx + 1]) {
      studio.selectedDestination = dest
    }
    let updaterInstance = AppUpdater()
    _updater = State(initialValue: updaterInstance)
    _workspace = State(initialValue: workspace)
    _studio = State(initialValue: studio)
    _agentChat = State(initialValue: agentChat)
    _videoChats = State(initialValue: VideoAgentChats(studio: studio, providers: providers))
    _mcp = State(initialValue: MCPServer(tools: MCPTools(workspace: workspace)))
    #if DEBUG
    if let captureIndex = args.firstIndex(of: "-FineTextCaptureDir") {
      if captureIndex + 1 < args.count {
        let outDir = URL(fileURLWithPath: args[captureIndex + 1], isDirectory: true)
        AppDelegate.debugCapture = {
          Task { @MainActor in
            await DebugScreenshotRunner.captureAll(
              to: outDir,
              studio: studio,
              agentChat: agentChat,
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
        .sheet(item: $navigation.intro, onDismiss: {
          DefaultsKey.store.set(true, forKey: DefaultsKey.hasSeenWelcome)
        }) { intro in
          switch intro {
          case .welcome: WelcomeSheet()
          case .whatsNew(let features): WhatsNewSheet(features: features)
          }
        }
        .environment(studio)
        .environment(workspace)
        .environment(providers)
        .environment(preferences)
        .environment(presets)
        .environment(updater)
        .defaultAppStorage(DefaultsKey.store)
        .modelContainer(container)
        .preferredColorScheme(forcedColorScheme)
    }
    .defaultSize(width: 1260, height: 820)
    .windowResizability(.contentMinSize)
    .defaultLaunchBehavior(.presented)
    .commands {
      FineTextWindowCommands()
    }

    Window("FineText Agent", id: AppNavigation.agentWindowID) {
      AgentWindowView(chat: agentChat)
        .environment(studio)
        .environment(workspace)
        .environment(providers)
        .environment(preferences)
        .environment(presets)
        .defaultAppStorage(DefaultsKey.store)
        .modelContainer(container)
        .preferredColorScheme(forcedColorScheme)
    }
    .defaultSize(width: 560, height: 760)
    .windowResizability(.contentMinSize)

    WindowGroup("Video", id: AppNavigation.videoAgentWindowID, for: VideoRefinementTarget.self) { $target in
      VideoAgentWindowView(chats: videoChats, target: target)
        .environment(studio)
        .environment(workspace)
        .environment(providers)
        .environment(preferences)
        .environment(presets)
        .defaultAppStorage(DefaultsKey.store)
        .modelContainer(container)
        .preferredColorScheme(forcedColorScheme)
    }
    .defaultSize(width: 1240, height: 800)
    .windowResizability(.contentMinSize)
    .restorationBehavior(.disabled)
    .commandsRemoved()

    MenuBarExtra {
      MenuContentView()
        .environment(studio)
        .environment(workspace)
        .environment(providers)
        .environment(preferences)
        .environment(presets)
        .environment(updater)
        .defaultAppStorage(DefaultsKey.store)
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
        .defaultAppStorage(DefaultsKey.store)
        .environment(mcp)
    }
  }
}

@MainActor struct FineTextWindowCommands: Commands {
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    CommandGroup(before: .help) {
      IntroMenuItems()
    }
    CommandGroup(after: .windowList) {
      Button("FineText Agent") {
        openWindow(id: AppNavigation.agentWindowID)
      }
      .keyboardShortcut("a", modifiers: [.command, .shift])
    }
  }
}

/// Sparkle updater. Only started when the build carries a public EdDSA key (CI release builds).
@MainActor @Observable final class AppUpdater {
  private let controller: SPUStandardUpdaterController
  let isConfigured: Bool

  init() {
    let key = (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? "").trimmed
    isConfigured = FineTextSession.current == .normal && !key.isEmpty && !key.hasPrefix("$(")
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
    agentChat: StudioAgentChat,
    workspace: Workspace,
    providers: ProviderStore,
    preferences: Preferences,
    presets: PresetStore,
    updater: AppUpdater,
    container: ModelContainer
  ) async {
    try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

    let previewAgent = ProcessInfo.processInfo.arguments.contains("-FineTextAgentPreview")
    if previewAgent {
      let appearances: [(NSAppearance.Name, ColorScheme, String)] = [
        (.aqua, .light, "light"),
        (.darkAqua, .dark, "dark"),
      ]
      for (appearanceName, colorScheme, modeLabel) in appearances {
        let appearance = NSAppearance(named: appearanceName)
        NSApp.appearance = appearance

        // 1. Empty state
        agentChat.startNewSession()
        studio.agentQueue = []
        await captureAgentWindow(
          chat: agentChat,
          studio: studio,
          workspace: workspace,
          providers: providers,
          preferences: preferences,
          presets: presets,
          container: container,
          appearance: appearance,
          colorScheme: colorScheme,
          outputURL: outputDir.appending(path: "agent-empty-\(modeLabel).png")
        )

        // 2. Transcript with JSON-rendered UI card + interactive question card
        agentChat.seedPreviewTranscript(includeQuestion: true)
        await captureAgentWindow(
          chat: agentChat,
          studio: studio,
          workspace: workspace,
          providers: providers,
          preferences: preferences,
          presets: presets,
          container: container,
          appearance: appearance,
          colorScheme: colorScheme,
          outputURL: outputDir.appending(path: "agent-rich-\(modeLabel).png")
        )
      }
      exit(0)
    }

    let previewInsights = ProcessInfo.processInfo.arguments.contains("-FineTextInsightPreview")
    if previewInsights {
      let thread = UUID()
      let firstQuestion = "Which flow gets the most engagement?"
      _ = await studio.runInsightQuery(question: firstQuestion,
        platformFilter: .x, daysWindow: 30, modelMode: .local, conversationID: thread, modelName: "Local on Mac")
      let second = await studio.runInsightQuery(question: "Do shorter openings get more replies on X?",
        platformFilter: .x, daysWindow: 30, modelMode: .cloud, conversationID: thread, modelName: "Preview agent") { prompt in
          assert(prompt.contains(firstQuestion))
          return """
          {"title":"Opening length and replies","answer":"Shorter openings had a higher median reply rate. Try leading with the news in your next post.","chart":"bars","inline":"comparison","followUp":"How do videos compare with images?"}
          """
        }
      assert(second.dashboard?.chart == .bars && second.conversationID == thread)
    }

    let root = StudioMainWindowView()
      .defaultAppStorage(DefaultsKey.store)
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

    let targets: [(StudioDestination, String)] = FineTextSession.current == .empty ? [
      (.flows, "flows"), (.accounts, "accounts"),
    ] : [
      (.drafts, "01-new-text"),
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
        .defaultAppStorage(DefaultsKey.store)
        .modelContainer(container)
        .preferredColorScheme(colorScheme)
      let themedHosting = NSHostingView(rootView: themedRoot)
      themedHosting.appearance = appearance
      window.appearance = appearance
      window.contentView = themedHosting
      window.makeKeyAndOrderFront(nil)
      NSApp.activate()

      for (dest, slug) in targets where !previewInsights || dest == .insights {
        studio.selectedDestination = dest
        try? await Task.sleep(for: .milliseconds(600))
        if studio.selectedDestination != dest {
          studio.selectedDestination = dest
          try? await Task.sleep(for: .milliseconds(600))
        }
        studio.clearOverlay()
        try? await Task.sleep(for: .milliseconds(150))
        guard studio.selectedDestination == dest else { continue }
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
      if previewInsights {
        let settings = CodingAgentsSettingsView()
          .defaultAppStorage(DefaultsKey.store)
          .frame(width: 700, height: 520).preferredColorScheme(colorScheme)
        let panel = NSWindow(contentViewController: NSHostingController(rootView: settings))
        panel.title = "Coding Agents"
        panel.appearance = appearance
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(2))
        panel.displayIfNeeded()
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-l", String(panel.windowNumber), "-x", outputDir.appending(path: "agents-\(modeLabel).png").path]
        try? capture.run()
        capture.waitUntilExit()
        panel.orderOut(nil)
      }
    }
    exit(0)
  }

  private static func captureAgentWindow(
    chat: StudioAgentChat,
    studio: StudioController,
    workspace: Workspace,
    providers: ProviderStore,
    preferences: Preferences,
    presets: PresetStore,
    container: ModelContainer,
    appearance: NSAppearance?,
    colorScheme: ColorScheme,
    outputURL: URL
  ) async {
    let view = AgentWindowView(chat: chat)
      .environment(studio)
      .environment(workspace)
      .environment(providers)
      .environment(preferences)
      .environment(presets)
      .defaultAppStorage(DefaultsKey.store)
      .modelContainer(container)
      .preferredColorScheme(colorScheme)
    let hosting = NSHostingView(rootView: view)
    hosting.appearance = appearance
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 580, height: 820),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    window.title = "FineText Agent"
    window.appearance = appearance
    window.contentView = hosting
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate()
    try? await Task.sleep(for: .milliseconds(700))
    hosting.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    try? FileManager.default.removeItem(at: outputURL)
    let capture = Process()
    capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    capture.arguments = ["-l", String(window.windowNumber), "-x", outputURL.path]
    try? capture.run()
    capture.waitUntilExit()
    if !FileManager.default.fileExists(atPath: outputURL.path),
       let viewToCapture = window.contentView?.superview ?? hosting as NSView?,
       let rep = viewToCapture.bitmapImageRepForCachingDisplay(in: viewToCapture.bounds) {
      viewToCapture.cacheDisplay(in: viewToCapture.bounds, to: rep)
      if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: outputURL)
      }
    }
    window.orderOut(nil)
  }
}
#endif
