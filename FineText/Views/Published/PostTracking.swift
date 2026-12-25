import SwiftUI

/// One place for a post's tracking: what is happening now, and the one thing to do about it.
struct PostTrackingCard: View {
  @Environment(StudioController.self) private var studio
  let post: PublishedPost
  let account: PublishingAccount?
  let onChooseAccount: () -> Void
  let onReconnect: () -> Void
  @State private var starting: PublishedPost?
  @State private var remaining: Int?
  @State private var refreshRequest = RefreshConfirmation()
  @State private var refreshing = false

  var body: some View {
    TimelineView(.everyMinute) { timeline in
      if let status = post.trackingStatus(account: account) { card(status, now: timeline.date) }
    }
    .confirmRefresh(refreshRequest, writesReports: studio.reportAuthor != nil)
    .startTracking($starting, account: account)
    .task(id: post.id) {
      remaining = nil
      guard let account, !account.isSimulated, post.canPauseTracking else { return }
      remaining = try? await studio.syncNumbers(for: post, force: true)?.remaining
    }
  }

  private func card(_ status: PublishedPost.TrackingStatus, now: Date) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 14) {
        summary(status, now: now).fixedSize()
        Spacer(minLength: 12)
        actions(status)
      }
      VStack(alignment: .leading, spacing: 12) {
        summary(status, now: now)
        actions(status)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    #if os(macOS)
    .padding(16)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
    #endif
  }

  private func summary(_ status: PublishedPost.TrackingStatus, now: Date) -> some View {
    HStack(spacing: 12) {
      Image(systemName: status.symbolName)
        .font(.title2)
        .foregroundStyle(status.color)
        .frame(width: 30)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(status.title).font(.headline)
        Text(detail(status, now: now)).font(.callout).foregroundStyle(.secondary)
          .accessibilityIdentifier("published.nextRefresh")
        if let last = post.lastRefreshSucceededAt {
          Text("Last refresh \(RelativeDateTimeFormatter().localizedString(for: min(last, now), relativeTo: now))")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func detail(_ status: PublishedPost.TrackingStatus, now: Date) -> String {
    switch status {
    case .on:
      let next = status.label(now: now)
      guard account?.isSimulated == false, let remaining, remaining > 0 else { return next }
      return "\(next) · \(remaining) left"
    case .off: return "Turn it on to get new numbers by themselves."
    case .chooseAccount: return "FineText needs an account to get the numbers."
    case .reconnect: return "\(post.platform.displayName) needs you to sign in again."
    case .unavailable: return "This account can’t share numbers for this post."
    }
  }

  @ViewBuilder private func actions(_ status: PublishedPost.TrackingStatus) -> some View {
    HStack(spacing: 8) {
      switch status {
      case .chooseAccount:
        Button("Choose Account…", action: onChooseAccount).buttonStyle(.borderedProminent)
      case .reconnect:
        Button("Sign In Again", action: onReconnect).buttonStyle(.borderedProminent)
      case .unavailable:
        EmptyView()
      case .on:
        refreshButton
        Button("Stop Tracking") { Task { await studio.stopTracking(post) } }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("published.tracking")
      case .off:
        if !post.isTrackingPaused { refreshButton }
        Button("Start Tracking") { starting = post }
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("published.tracking")
      }
    }
    .fixedSize()
  }

  private var refreshButton: some View {
    Button("Refresh Now") {
      let accounts = [account].compactMap(\.self)
      refreshRequest.ask([post], accounts: accounts) { Task { await refresh() } }
    }
    .buttonStyle(.bordered)
    .disabled(refreshing)
  }

  private func refresh() async {
    refreshing = true
    defer { refreshing = false }
    studio.showOverlay("Refreshing…", symbol: "arrow.clockwise", isWorking: true)
    let service = PerformanceTrackingService(context: studio.context)
    let snapshot = await service.refresh(post: post, account: account, manual: true)
    studio.reloadAll()
    if let snapshot, !snapshot.isGap {
      studio.showOverlay("Numbers updated", symbol: "checkmark.circle")
      if !snapshot.isProcessing { studio.writeReports(for: [post]) }
    } else {
      studio.showOverlay(service.lastError ?? "Couldn’t refresh this post. Try again later.", symbol: "exclamationmark.triangle", isError: true)
    }
  }
}

extension PublishedPost.TrackingStatus {
  var title: String {
    switch self {
    case .on: "Tracking is on"
    case .off: "Tracking is off"
    case .chooseAccount, .reconnect, .unavailable: label()
    }
  }

  var symbolName: String {
    switch self {
    case .on: "clock.badge.checkmark.fill"
    case .off: "moon.zzz.fill"
    case .chooseAccount: "person.crop.circle.badge.plus"
    case .reconnect: "exclamationmark.triangle.fill"
    case .unavailable: "eye.slash.fill"
    }
  }

  var color: Color {
    switch self {
    case .on: .green
    case .chooseAccount, .reconnect: .orange
    case .off, .unavailable: .secondary
    }
  }
}

/// The short version for a list of posts.
struct PostTrackingLabel: View {
  let status: PublishedPost.TrackingStatus

  var body: some View {
    TimelineView(.everyMinute) { timeline in
      HStack(spacing: 4) {
        Image(systemName: status.symbolName).foregroundStyle(status.color)
        Text(status.label(now: timeline.date)).lineLimit(1)
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }
}

extension View {
  /// Starts tracking the post put in `post`. A choice of how long is the only question, and it shows the price.
  func startTracking(_ post: Binding<PublishedPost?>, account: PublishingAccount?) -> some View {
    modifier(StartTracking(post: post, account: account))
  }
}

private struct StartTracking: ViewModifier {
  @Environment(StudioController.self) private var studio
  @Binding var post: PublishedPost?
  let account: PublishingAccount?

  private struct Offer {
    let post: PublishedPost
    let price: Int
  }
  @State private var offer: Offer?
  @State private var working = false

  func body(content: Content) -> some View {
    content
      .sensoryFeedback(.selection, trigger: offer?.post.id)
      .onChange(of: post?.id) {
        guard let post else { return }
        self.post = nil
        Task { await prepare(post) }
      }
      .confirmationDialog("How long should FineText track this post?", isPresented: Binding(
        get: { offer != nil }, set: { if !$0 { offer = nil } }), titleVisibility: .visible, presenting: offer) { offer in
        ForEach([1, 3, 7], id: \.self) { days in
          let refreshes = days * Int(86400 / PerformanceTrackingService.scheduledInterval)
          let points = refreshes * offer.price
          Button("\(days) \(days == 1 ? "day" : "days") · up to \(points) \(points == 1 ? "point" : "points")") {
            Task { await start(offer.post, refreshes: refreshes, price: offer.price) }
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("New numbers arrive every 6 hours, even when the app is closed. You can stop anytime.")
      }
  }

  private func prepare(_ post: PublishedPost) async {
    guard !working, let account else { return }
    if account.isSimulated { return await start(post) }
    guard !account.isBudgetExhausted else {
      return studio.showOverlay("This account used all its refreshes this month.", symbol: "exclamationmark.triangle", isError: true)
    }
    working = true
    defer { working = false }
    do {
      guard let price = try await PostServer.prices()["analytics"] else { throw URLError(.badServerResponse) }
      offer = Offer(post: post, price: price)
    } catch { fail(error) }
  }

  private func start(_ post: PublishedPost, refreshes: Int = 0, price: Int = 0) async {
    guard let account else { return }
    studio.showOverlay("Starting…", symbol: "clock", isWorking: true)
    do {
      try await PerformanceTrackingService(context: studio.context).startTracking(post, account: account, refreshes: refreshes, price: price)
      studio.showOverlay("Tracking started", symbol: "checkmark.circle")
    } catch { fail(error) }
  }

  private func fail(_ error: any Error) {
    studio.showOverlay("Couldn’t start tracking: \(error.localizedDescription)", symbol: "exclamationmark.triangle", isError: true)
  }
}

extension StudioController {
  func stopTracking(_ post: PublishedPost) async {
    do {
      try await PerformanceTrackingService.stop(post)
      try PerformanceTrackingService(context: context).setTrackingPaused(true, for: post)
      showOverlay("Tracking stopped", symbol: "moon.zzz")
    } catch {
      showOverlay("Couldn’t stop tracking: \(error.localizedDescription)", symbol: "exclamationmark.triangle", isError: true)
    }
  }
}
