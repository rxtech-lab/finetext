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
  @State private var mediumCapabilities: PostServer.MediumTrackingCapabilities?
  @State private var mediumRefreshPrice: Int?
  @State private var refreshRequest = RefreshConfirmation()
  @State private var refreshing = false

  var body: some View {
    TimelineView(.everyMinute) { timeline in
      if let status = post.trackingStatus(account: account) { card(status, now: timeline.date) }
    }
    .confirmRefresh(refreshRequest, writesReports: studio.reportAuthor != nil)
    .startTracking($starting, account: account)
    .confirmationDialog(
      mediumRefreshPrice.map { "Refresh public Medium stats for \($0) \($0 == 1 ? "point" : "points")?" } ?? "",
      isPresented: Binding(get: { mediumRefreshPrice != nil }, set: { if !$0 { mediumRefreshPrice = nil } }),
      titleVisibility: .visible
    ) {
      if let price = mediumRefreshPrice {
        Button("Refresh Public Stats (\(price) \(price == 1 ? "pt" : "pts"))") {
          Task { await refresh(expectedPrice: price, consent: true) }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Automatic tracking updates public Claps and Responses only. Views and Reads are always logged free manually.")
    }
    .task(id: post.id) {
      remaining = nil
      mediumCapabilities = nil
      if post.platform == .medium {
        guard FineTextSession.current == .normal, account?.isSimulated != true else { return }
        mediumCapabilities = try? await PostServer.mediumCapabilities(
          postID: post.id,
          publicationKey: post.mediumMetadata?.publicationKey,
          accountID: account?.remoteAccountID,
          remoteID: post.remotePostID.trimmed.isEmpty ? nil : post.remotePostID
        )
        if post.canPauseTracking {
          remaining = try? await studio.syncNumbers(for: post, force: true)?.remaining
        }
        return
      }
      guard let account, !account.isSimulated, post.canPauseTracking else { return }
      if post.platform == .flowcyBlog {
        if !post.isTrackingPaused && account.canAutoRefreshAnalytics && (post.nextRefreshAt ?? .distantPast) <= .now {
          _ = await PerformanceTrackingService(context: studio.context).refresh(post: post, account: account)
        }
        return
      }
      remaining = try? await studio.syncNumbers(for: post, force: true)?.remaining
    }
  }

  private var mediumAutoAvailable: Bool {
    guard post.platform == .medium else { return true }
    if account?.isSimulated == true { return post.supportsAutomaticCollection }
    return post.supportsAutomaticCollection && (mediumCapabilities?.eligible ?? false)
  }

  private func card(_ status: PublishedPost.TrackingStatus, now: Date) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 14) {
        summary(status, now: now)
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
          Text("Last automatic refresh \(RelativeDateTimeFormatter().localizedString(for: min(last, now), relativeTo: now))")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }

  private func detail(_ status: PublishedPost.TrackingStatus, now: Date) -> String {
    if post.platform == .medium {
      switch status {
      case .manualOnly:
        if post.mediumPublishStatus == "draft" {
          return "Medium drafts use free manual stats. Publish publicly to enable optional automatic Claps and Responses updates."
        }
        if post.mediumPublishStatus == "unlisted" {
          return "Unlisted Medium stories use free manual stats and are excluded from automatic public collection."
        }
        return "Automatic tracking requires a verified public Medium publication. Log Views, Reads, Claps, and Responses free anytime."
      case .delayed(let notice):
        return "\(notice) Last known numbers remain visible and manual stats stay available."
      case .on:
        let next = status.label(now: now)
        let base = "Updates public Claps and Responses only · \(next)"
        guard account?.isSimulated == false, let remaining, remaining > 0 else { return base }
        return "\(base) · \(remaining) left"
      case .off:
        if let caps = mediumCapabilities, !caps.available {
          return caps.reason ?? "Automatic public tracking isn’t enabled on this server. Log stats free anytime."
        }
        return "Opt in to automatic public Claps and Responses updates, or log all four metrics free manually."
      case .reconnect:
        return "Medium needs you to sign in again. Free manual stats remain available."
      case .chooseAccount, .unavailable:
        return "Log Views, Reads, Claps, and Responses free anytime."
      }
    }
    switch status {
    case .on:
      let next = status.label(now: now)
      guard account?.isSimulated == false, let remaining, remaining > 0 else { return next }
      return "\(next) · \(remaining) left"
    case .off: return "Turn it on to get new numbers by themselves."
    case .chooseAccount: return "FineText needs an account to get the numbers."
    case .reconnect: return "\(post.platform.displayName) needs you to sign in again."
    case .unavailable: return "This account can’t share numbers for this post."
    case .manualOnly: return "Log stats manually in Published."
    case .delayed(let notice): return notice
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
      case .manualOnly:
        if post.platform == .medium, let receipt = mediumCapabilities?.restorableReceipt,
           let matched = studio.accounts.first(where: { $0.platform == .medium && $0.remoteAccountID == receipt.accountID }) {
          Button("Restore Verified Link") { restoreMediumReceipt(receipt, account: matched) }
            .buttonStyle(.bordered)
        }
      case .delayed:
        if mediumAutoAvailable {
          refreshButton
          Button("Server Tracking") { starting = post }
            .buttonStyle(.bordered)
        }
      case .on:
        if mediumAutoAvailable { refreshButton }
        Button("Stop Tracking") { Task { await studio.stopTracking(post) } }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("published.tracking")
      case .off:
        if post.platform == .medium {
          if mediumAutoAvailable {
            refreshButton
            Button("Server Tracking") { starting = post }
              .buttonStyle(.borderedProminent)
              .accessibilityIdentifier("published.tracking")
          }
        } else {
          if !post.isTrackingPaused { refreshButton }
          Button("Start Tracking") { starting = post }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("published.tracking")
        }
      }
    }
    .fixedSize()
  }

  private var refreshButton: some View {
    Button(post.platform == .medium ? "Refresh Public Stats" : "Refresh Now") {
      if post.platform == .medium {
        if account?.isSimulated == true {
          Task { await refresh(expectedPrice: 0, consent: true) }
        } else {
          Task { await prepareMediumRefresh() }
        }
      } else {
        let accounts = [account].compactMap(\.self)
        refreshRequest.ask([post], accounts: accounts) { Task { await refresh() } }
      }
    }
    .buttonStyle(.bordered)
    .disabled(refreshing)
  }

  private func prepareMediumRefresh() async {
    refreshing = true
    defer { refreshing = false }
    do {
      let caps = try await PostServer.mediumCapabilities(
        postID: post.id,
        publicationKey: post.mediumMetadata?.publicationKey,
        accountID: account?.remoteAccountID,
        remoteID: post.remotePostID
      )
      mediumCapabilities = caps
      guard caps.eligible else {
        studio.showOverlay(caps.reason ?? "Automatic public tracking isn’t available for this story.", symbol: "info.circle", isError: false)
        return
      }
      mediumRefreshPrice = caps.pricePerRefresh
    } catch {
      studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
    }
  }

  private func restoreMediumReceipt(_ receipt: PostServer.MediumTrackingCapabilities.RestorableReceipt, account: PublishingAccount) {
    do {
      try PublishingService(context: studio.context).restoreMediumReceipt(
        publicationKey: receipt.publicationKey,
        account: account,
        remoteID: receipt.remoteID,
        publishStatus: receipt.publishStatus,
        for: post
      )
      studio.reloadAll()
      studio.showOverlay("Verified Medium publication restored", symbol: "checkmark.seal.fill")
    } catch {
      studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
    }
  }

  private func refresh(expectedPrice: Int? = nil, consent: Bool = false) async {
    refreshing = true
    defer { refreshing = false }
    studio.showOverlay("Refreshing…", symbol: "arrow.clockwise", isWorking: true)
    let service = PerformanceTrackingService(context: studio.context)
    let snapshot = await service.refresh(post: post, account: account, manual: true, expectedPrice: expectedPrice, consent: consent)
    studio.reloadAll()
    if let snapshot, !snapshot.isGap {
      studio.showOverlay(post.platform == .medium ? "Public Claps and Responses updated" : "Numbers updated", symbol: "checkmark.circle")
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
    case .manualOnly: "Manual stats"
    case .delayed: "Refresh delayed"
    case .chooseAccount, .reconnect, .unavailable: label()
    }
  }

  var symbolName: String {
    switch self {
    case .on: "clock.badge.checkmark.fill"
    case .off: "moon.zzz.fill"
    case .manualOnly: "pencil.and.list.clipboard"
    case .delayed: "clock.badge.exclamationmark"
    case .chooseAccount: "person.crop.circle.badge.plus"
    case .reconnect: "exclamationmark.triangle.fill"
    case .unavailable: "eye.slash.fill"
    }
  }

  var color: Color {
    switch self {
    case .on: .green
    case .chooseAccount, .reconnect, .delayed: .orange
    case .off, .unavailable, .manualOnly: .secondary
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
          Button("\(days) \(days == 1 ? "day" : "days") (\(refreshes) refreshes) · up to \(points) \(points == 1 ? "point" : "points")") {
            Task { await start(offer.post, refreshes: refreshes, price: offer.price, consent: true) }
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: { offer in
        if offer.post.platform == .medium {
          Text("Automatic tracking updates public Claps and Responses every 6 hours (\(offer.price) \(offer.price == 1 ? "point" : "points") per successful refresh). Views and Reads stay manual and free. You can stop anytime.")
        } else {
          Text("New numbers arrive every 6 hours, even when the app is closed. You can stop anytime.")
        }
      }
  }

  private func prepare(_ post: PublishedPost) async {
    guard !working, let account else { return }
    if post.platform == .medium && !post.supportsAutomaticCollection {
      return studio.showOverlay("Server Tracking is only available for verified public Medium stories.", symbol: "info.circle", isError: false)
    }
    if account.isSimulated || post.platform == .flowcyBlog {
      return await start(post, consent: true)
    }
    guard !account.isBudgetExhausted else {
      return studio.showOverlay("This account used all its refreshes this month.", symbol: "exclamationmark.triangle", isError: true)
    }
    working = true
    defer { working = false }
    do {
      if post.platform == .medium {
        let caps = try await PostServer.mediumCapabilities(
          postID: post.id,
          publicationKey: post.mediumMetadata?.publicationKey,
          accountID: account.remoteAccountID,
          remoteID: post.remotePostID
        )
        guard caps.eligible else {
          return studio.showOverlay(caps.reason ?? "Automatic Medium tracking is unavailable.", symbol: "info.circle", isError: false)
        }
        offer = Offer(post: post, price: caps.pricePerRefresh)
      } else {
        guard let price = try await PostServer.prices()["analytics"] else { throw URLError(.badServerResponse) }
        offer = Offer(post: post, price: price)
      }
    } catch { fail(error) }
  }

  private func start(_ post: PublishedPost, refreshes: Int = 0, price: Int = 0, consent: Bool = false) async {
    guard let account else { return }
    studio.showOverlay("Starting…", symbol: "clock", isWorking: true)
    do {
      try await PerformanceTrackingService(context: studio.context).startTracking(
        post, account: account, refreshes: refreshes, price: price, consent: consent
      )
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
