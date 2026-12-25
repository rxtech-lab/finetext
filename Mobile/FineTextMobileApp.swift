import SwiftData
import SwiftUI

@main
struct FineTextMobileApp: App {
  private let workspace: StudioPersistence.ContainerResult
  @State private var studio: MobileStudio
  @State private var chat: StudioAgentChat

  init() {
    let workspace = StudioPersistence.openWorkspace(for: .current)
    let studio = MobileStudio(context: workspace.container.mainContext, storageHealth: workspace.health, feedback: Feedback())
    if workspace.syncs { CloudSync.shared.start(context: workspace.container.mainContext) { studio.reloadAll() } }
    GenerationNotifier.shared.start { id, draftID in studio.openGeneration(id, draftID: draftID) }
    let chat = StudioAgentChat(studio: studio, providers: studio.providers)
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("-FineTextAgentPreview") { chat.seedPreviewTranscript(includeQuestion: false) }
    #endif
    self.workspace = workspace
    _studio = State(initialValue: studio)
    _chat = State(initialValue: chat)
  }

  var body: some Scene {
    WindowGroup {
      MobileWorkspace()
        #if DEBUG
        .transformEnvironment(\.openURL) { action in
          if FineTextSession.current == .demo && CommandLine.arguments.contains("-FineTextMockBrowser") {
            // Exercise the share completion without opening another app or sending a caption.
            action = OpenURLAction { _ in .handled }
          }
        }
        #endif
        .environment(studio)
        .environment(chat)
        .environment(studio.feedback)
        .environment(\.storageHealth, workspace.health)
    }
    .modelContainer(workspace.container)
  }
}

extension EnvironmentValues {
  @Entry var storageHealth: StorageHealth = .temporary(reason: "No workspace")
}

@MainActor @Observable
final class Feedback {
  struct Notice: Identifiable {
    let id = UUID()
    let message: String
    let symbol: String
    let error: Bool
    let working: Bool
  }
  var notice: Notice?

  /// A working notice stays until the next one replaces it.
  func show(_ message: String, symbol: String? = nil, error: Bool = false, working: Bool = false) {
    notice = Notice(message: message, symbol: symbol ?? (error ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"),
                    error: error, working: working)
    if !working { error ? Haptics.failure() : Haptics.success() }
  }

  @discardableResult
  func save(_ context: ModelContext, _ message: String) -> Bool {
    do {
      try context.save()
      show(message)
      return true
    } catch {
      context.rollback()
      show(error.localizedDescription, error: true)
      return false
    }
  }
}

struct StatusOverlay: ViewModifier {
  @Environment(Feedback.self) private var feedback

  func body(content: Content) -> some View {
    content.overlay(alignment: .bottom) {
      if let notice = feedback.notice {
        HStack(spacing: 10) {
          if notice.working { ProgressView() } else {
            Image(systemName: notice.symbol).foregroundStyle(notice.error ? Color.orange : .accentColor)
          }
          Text(notice.message).lineLimit(4)
        }
          .font(.subheadline.weight(.medium))
          .padding(.horizontal, 18).padding(.vertical, 12)
          .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
          .padding(.horizontal).padding(.bottom, 64).allowsHitTesting(false)
          .transition(.move(edge: .bottom).combined(with: .opacity))
          .task(id: notice.id) {
            if notice.working { return }
            try? await Task.sleep(for: .seconds(notice.error ? 6 : 2))
            if !Task.isCancelled, feedback.notice?.id == notice.id { feedback.notice = nil }
          }
      }
    }
    .animation(.snappy, value: feedback.notice?.id)
  }
}

struct EditorSheet<Content: View>: View {
  @Environment(\.dismiss) private var dismiss
  let title: String
  var action = "Save"
  var disabled = false
  let save: () -> Void
  @ViewBuilder let content: () -> Content

  var body: some View {
    NavigationStack {
      Form { content() }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) { Button(action, action: save).disabled(disabled) }
        }
    }
    .modifier(StatusOverlay())
  }
}

private struct MobileWorkspace: View {
  @Environment(\.storageHealth) private var health
  @Query(filter: #Predicate<ContentDraft> { !$0.isArchived }) private var drafts: [ContentDraft]
  @Query(filter: #Predicate<Workflow> { !$0.isDeleted }) private var flows: [Workflow]
  @Query private var media: [MediaAsset]
  @Query private var posts: [PublishedPost]
  @Query private var compositions: [PlatformComposition]
  @Environment(MobileStudio.self) private var studio
  @State private var settings = false

  var body: some View {
    @Bindable var studio = studio
    let destination = studio.destination
    NavigationSplitView(columnVisibility: $studio.sidebar, preferredCompactColumn: $studio.column) {
      List(selection: $studio.destination) {
        Section("Workspace") {
          link(.insights)
          link(.drafts, drafts.count)
          link(.flows, flows.count)
          link(.mediaLibrary, media.count)
          link(.menuBarHistory)
        }
        Section("Publishing") {
          link(.composer, compositions.count)
          link(.published, posts.count)
          link(.blog)
          link(.accounts)
        }
      }
      .navigationTitle("FineText")
      .toolbar {
        Button("Assistant", systemImage: "sparkles") { studio.openAssistant() }.accessibilityIdentifier("assistant.open")
      }
      .safeAreaInset(edge: .bottom) {
        HStack {
          if FineTextSession.current != .normal {
            Label("Demo session", systemImage: "rectangle.dashed")
          } else {
            let sync = CloudSync.shared
            Label(health.isPersistent ? sync.title : health.statusLabel,
                  systemImage: health.isPersistent ? sync.symbolName : "exclamationmark.triangle")
          }
          Spacer()
          Button("Settings", systemImage: "gearshape") { settings = true }
            .font(.title3).labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
        }.font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 20)
      }
    } detail: {
      NavigationStack {
        Group {
          switch destination {
          case .drafts: DraftsWorkspace()
          case .flows: FlowList()
          case .mediaLibrary: MediaLibrary()
          case .menuBarHistory: QuickEditHistory()
          case .composer: Composer()
          case .published: PublishedList()
          case .insights: InsightsView()
          case .blog: FlowcyBlogView()
          case .accounts: Accounts()
          case nil: ContentUnavailableView("Select a section", systemImage: "sidebar.left")
          }
        }
        .navigationTitle(destination.map(title) ?? "FineText")
      }.id(destination)
    }
    .navigationSplitViewStyle(.balanced)
    .safeAreaInset(edge: .top) {
      if !health.isPersistent {
        Label("Temporary storage. Export changes before closing.", systemImage: "exclamationmark.triangle")
          .font(.footnote).padding(8).frame(maxWidth: .infinity).background(.orange.opacity(0.2))
      }
    }
    .sensoryFeedback(.selection, trigger: destination)
    .sheet(isPresented: $settings) { MobileSettings() }
    .sheet(isPresented: $studio.showsAssistant) {
      AgentPanel { studio.showsAssistant = false }.modifier(StatusOverlay())
    }
    .modifier(StatusOverlay())
  }

  private func title(_ item: StudioDestination) -> String {
    item == .menuBarHistory ? "Quick Edit" : item.title
  }

  private func link(_ item: StudioDestination, _ count: Int = 0) -> some View {
    NavigationLink(value: item) { Label(title(item), systemImage: item.symbolName) }.badge(count).accessibilityIdentifier("section." + item.rawValue)
  }
}

struct PlatformLabel: View {
  let platform: PublishingPlatform

  var body: some View {
    Label(platform.displayName, systemImage: platform.symbolName)
  }
}

struct PlatformPicker: View {
  @Binding var platforms: [PublishingPlatform]

  var body: some View {
    ForEach(PublishingPlatform.socialPlatforms) { platform in
      Toggle(isOn: Binding(get: { platforms.contains(platform) }, set: { enabled in
        if enabled { platforms.append(platform) } else { platforms.removeAll { $0 == platform } }
      })) { PlatformLabel(platform: platform) }
    }
  }
}
