import SwiftData
import SwiftUI

/// FineText's first page: a dashboard of components the user arranges and the app's agent can extend.
struct InsightsView: View {
  @Environment(StudioController.self) private var studio
  #if os(macOS)
  @Environment(\.openWindow) private var openWindow
  #endif
  /// Redraws when reports are saved here or by the agent.
  @Query(sort: \InsightReport.createdAt, order: .reverse) private var reports: [InsightReport]
  #if os(iOS)
  @Query private var savedPosts: [PublishedPost]
  #endif

  private enum Sheet: Identifiable {
    case add, layouts, reports, link
    case detail(InsightWidget)

    var id: String {
      switch self {
      case .add: "add"
      case .layouts: "layouts"
      case .reports: "reports"
      case .link: "link"
      case .detail(let widget): widget.id.uuidString
      }
    }
  }
  @State private var sheet: Sheet?
  @State private var customizing = false
  @State private var refreshing = false
  @State private var refreshRequest = RefreshConfirmation()

  private var posts: [PublishedPost] {
    #if os(macOS)
    studio.analyticsPosts
    #else
    savedPosts.isEmpty ? [] : studio.publishedPosts
    #endif
  }

  var body: some View {
    let store = studio.insights
    let data = store.dataset(for: posts)
    VStack(spacing: 0) {
      filters(data)
      Divider()
      if store.widgets.isEmpty {
        ContentUnavailableView {
          Label("Build Your Dashboard", systemImage: "rectangle.badge.plus")
        } description: {
          Text("Start from a layout, or add the components you want to track.")
        } actions: {
          Button("Choose a Layout") { sheet = .layouts }.buttonStyle(.borderedProminent)
          Button("Add Component") { sheet = .add }
        }
        .frame(maxHeight: .infinity)
      } else if data.posts.isEmpty && !customizing {
        ContentUnavailableView {
          Label("See How Your Posts Perform", systemImage: "chart.line.uptrend.xyaxis")
        } description: {
          Text("Your dashboard fills in once you publish from FineText, or add a link to a post that is already live.")
        } actions: {
          Button("Add Published Link") { sheet = .link }.buttonStyle(.borderedProminent)
          Button("Write a Draft") { openDrafts() }
        }
        .frame(maxHeight: .infinity)
      } else {
        InsightBoard(store: store, data: data, customizing: customizing, onOpen: { sheet = .detail($0) }) { change($0.component) }
      }
    }
    #if os(iOS)
    .background(Color(uiColor: .systemGroupedBackground))
    #endif
    .confirmRefresh(refreshRequest)
    .toolbar { toolbar }
    .task {
      for post in posts where !post.isTrackingPaused {
        if Task.isCancelled { break }
        _ = try? await PerformanceTrackingService.sync(post)
      }
    }
    .sheet(item: $sheet) { sheet in
      Group {
        switch sheet {
        case .add: AddInsightSheet(data: data, onAskAgent: create)
        case .layouts: InsightLayoutsSheet()
        case .reports: InsightReportsSheet(reports: reports)
        case .link:
          PublishedLinkSheet { _ in
            studio.reloadAll()
            studio.showOverlay("Added to Published", symbol: "link.badge.plus")
          }
        case .detail(let widget):
          InsightDetailSheet(component: widget.component, data: data, scope: store.scope) { change(widget.component) }
        }
      }
      #if os(macOS)
      .overlay(alignment: .bottom) {
        // The window's own status sits behind a sheet.
        if let overlay = studio.actionOverlay {
          ActionStatusOverlayView(overlay: overlay).allowsHitTesting(false).padding(.bottom, 18)
        }
      }
      #else
      .modifier(StatusOverlay())
      #endif
    }
    .onChange(of: studio.showsInsightReports, initial: true) {
      guard studio.showsInsightReports else { return }
      studio.showsInsightReports = false
      sheet = .reports
    }
  }

  // MARK: Filters

  private func filters(_ data: InsightDataset) -> some View {
    let selected = data.posts(in: studio.insights.scope), measured = selected.count { !$0.observations.isEmpty }
    // Gives up the note before the pickers wrap, then stacks them at the largest text sizes.
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        pickers
        Spacer(minLength: 0)
        Group {
          if customizing && !studio.insights.widgets.isEmpty {
            #if os(macOS)
            Text("Drag cards to move them, or a corner to resize.")
            #else
            Text("Use the handles to move or resize.")
            #endif
          } else if !selected.isEmpty {
            Text("\(measured) of \(selected.count) posts measured")
              .help(data.updatedAt.map { "Last measured \($0.formatted(.relative(presentation: .named)))" } ?? "")
          }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
        .frame(minWidth: 84, idealWidth: 84, maxWidth: .infinity, alignment: .trailing)
      }
      HStack(spacing: 8) { pickers }.frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: .leading, spacing: 4) { pickers }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .labelsHidden()
    .pickerStyle(.menu)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, 18)
    .padding(.vertical, 9)
  }

  @ViewBuilder private var pickers: some View {
    @Bindable var store = studio.insights
    Picker("Period", selection: $store.scope.days) {
      ForEach(InsightScope.periods, id: \.self) { Text(InsightScope.periodTitle($0)).tag($0) }
    }
    .fixedSize()
    .accessibilityIdentifier("insights.period")
    Picker("Platform", selection: $store.scope.platform) {
      Text("All platforms").tag(nil as PublishingPlatform?)
      ForEach(PublishingPlatform.socialPlatforms, id: \.self) { Text($0.displayName).tag(Optional($0)) }
    }
    .fixedSize()
    .accessibilityIdentifier("insights.platform")
  }

  // MARK: Toolbar

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    if customizing {
      ToolbarItem(placement: .primaryAction) {
        Button("Undo", systemImage: "arrow.uturn.backward") { undo() }
          .keyboardShortcut("z", modifiers: .command)
          .disabled(!studio.insights.canUndo)
          .help("Undo the last change")
      }
      ToolbarItem(placement: .primaryAction) { addButton }
      ToolbarItem(placement: .primaryAction) {
        Button("Done") { setCustomizing(false) }
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("insights.done")
      }
    } else {
      ToolbarItem(placement: .primaryAction) { TopUpButton() }
      ToolbarItem(placement: .primaryAction) {
        Menu("Dashboard Options", systemImage: "ellipsis.circle") {
          Button("Customize Dashboard", systemImage: "square.resize") { setCustomizing(true) }
          Button("Choose a Layout…", systemImage: "square.grid.2x2") { sheet = .layouts }
          Button("Undo Dashboard Change", systemImage: "arrow.uturn.backward") { undo() }.disabled(!studio.insights.canUndo)
          Divider()
          Button("Refresh Analytics", systemImage: "arrow.clockwise") {
            refreshRequest.ask(posts, accounts: studio.accounts) { refresh() }
          }.disabled(refreshing || posts.isEmpty)
          Button("Reports…", systemImage: "doc.text.magnifyingglass") { sheet = .reports }
        }
        .accessibilityIdentifier("insights.options")
      }
      #if os(macOS)
      ToolbarItem(placement: .primaryAction) {
        Button("Customize", systemImage: "square.resize") { setCustomizing(true) }
          .labelStyle(.titleAndIcon)
          .help("Move, resize or remove components")
          .accessibilityIdentifier("insights.customize")
      }
      #endif
      ToolbarItem(placement: .primaryAction) { addButton }
    }
  }

  private var addButton: some View {
    Button("Add Component", systemImage: "rectangle.badge.plus") { sheet = .add }
      .help("Add a component to the dashboard")
      .accessibilityIdentifier("insights.add")
  }

  // MARK: Actions

  private func setCustomizing(_ value: Bool) {
    withAnimation(.snappy) { customizing = value }
    Haptics.tap()
  }

  private func undo() {
    withAnimation(.snappy) { studio.insights.undo() }
    Haptics.tap()
  }

  private func refresh() {
    refreshing = true
    Task {
      await studio.refreshPublishedAnalytics()
      refreshing = false
    }
  }

  private func openDrafts() {
    #if os(macOS)
    studio.createNewDraft()
    #else
    studio.createDraft()
    #endif
  }

  private func create() {
    ask("Create an Insights component that shows ")
  }

  private func change(_ component: InsightComponent) {
    ask("Change the “\(component.title)” Insights component (\(component.id)): ")
  }

  /// The app has one agent. Insights only hands it a prompt to finish.
  private func ask(_ prompt: String) {
    studio.agentPrompt = prompt
    #if os(macOS)
    openWindow(id: AppNavigation.agentWindowID)
    #else
    studio.openAssistant()
    #endif
  }
}
