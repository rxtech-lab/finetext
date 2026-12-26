import Foundation
import SwiftData

/// Mirrors server observations into SwiftData. Demo sessions use simulated connectors.
@MainActor final class PerformanceTrackingService {
  private let context: ModelContext
  let registry: PublishingConnectorRegistry

  init(context: ModelContext, registry: PublishingConnectorRegistry = .live) {
    self.context = context
    self.registry = registry
  }

  private(set) var lastError: String?
  /// The posts that got new numbers from the last `refreshDuePosts`.
  private(set) var refreshedPosts: [PublishedPost] = []

  private static func ownerKey(_ post: PublishedPost) -> String { "serverTracking." + post.id.uuidString }

  private static func owner(_ post: PublishedPost) throws -> String {
    #if canImport(RxAuthSwift)
    if let user = FlowcyAccount.shared.user?.id, !user.isEmpty,
       DefaultsKey.store.string(forKey: ownerKey(post)).map({ $0 == user }) ?? true { return user }
    #endif
    throw PostServer.Failure(status: 401, message: "Sign in with the Flowcy account used to schedule this post.")
  }

  static func registerOwner(_ post: PublishedPost) throws {
    let user = try owner(post)
    DefaultsKey.store.set(user, forKey: ownerKey(post))
  }

  static func stop(_ post: PublishedPost, delete: Bool = false) async throws {
    guard DefaultsKey.store.string(forKey: ownerKey(post)) != nil else { return }
    _ = try owner(post)
    _ = try await PostServer.tracking(delete ? "delete" : "pause", postID: post.id)
    if delete { DefaultsKey.store.removeObject(forKey: ownerKey(post)) }
  }

  static func stopSchedules(for account: PublishingAccount, posts: [PublishedPost]) async throws {
    for post in posts where post.accountID == account.id { try await stop(post) }
  }

  /// Applies a server history payload onto a local `PublishedPost`, deduplicating by stable `observationID`
  /// (keeping distinct observations with identical timestamps separate) and falling back to timestamp matching only for legacy rows.
  @discardableResult
  static func applyHistory(_ history: PostServer.History, to post: PublishedPost) -> Bool {
    var changed = false
    for observation in history.snapshots ?? [] {
      let date = Date(timeIntervalSince1970: observation.capturedAt)
      let normalizedRaw = Dictionary(uniqueKeysWithValues: observation.metrics.map { ($0.key, Optional($0.value)) })

      if let obsID = observation.observationID {
        let existing = post.snapshots.first { $0.id == obsID }
          ?? observation.manualEntryID.flatMap { entryID in post.snapshots.first { $0.manualEntryID == entryID } }
        if let existing {
          if let entryID = observation.manualEntryID { existing.manualEntryID = entryID }
          if existing.rawMetrics != normalizedRaw {
            existing.rawMetrics = normalizedRaw
            changed = true
          }
          continue
        }
      } else if let id = observation.manualEntryID {
        let existing = post.snapshots.first { $0.manualEntryID == id } ?? post.snapshots.first {
          $0.manualEntryID == nil && abs($0.capturedAt.timeIntervalSince(date)) < 0.0005 && post.canEditCount($0)
        }
        if let existing {
          existing.manualEntryID = id
          if existing.rawMetrics != normalizedRaw {
            existing.rawMetrics = normalizedRaw
            changed = true
          }
          continue
        }
      } else if post.snapshots.contains(where: { $0.manualEntryID == nil && abs($0.capturedAt.timeIntervalSince(date)) < 0.001 }) {
        continue
      }

      let snapshot = MetricSnapshot(
        id: observation.observationID ?? observation.manualEntryID ?? UUID(),
        postID: post.id,
        capturedAt: date,
        hoursSincePublish: max(0, date.timeIntervalSince(post.publishedAt) / 3600),
        metrics: observation.values
      )
      changed = true
      snapshot.manualEntryID = observation.manualEntryID
      post.snapshots.append(snapshot)
      if observation.manualEntryID == nil {
        post.lastRefreshSucceededAt = max(post.lastRefreshSucceededAt ?? .distantPast, date)
      }
    }
    let next = history.remaining > 0 ? history.nextRefreshAt.map(Date.init(timeIntervalSince1970:)) : nil
    if post.nextRefreshAt != next { post.nextRefreshAt = next }
    return changed
  }

  @discardableResult
  static func sync(_ post: PublishedPost, force: Bool = false, onChange: () -> Void = {}) async throws -> PostServer.History? {
    guard post.platform != .flowcyBlog else { return nil }
    guard force || DefaultsKey.store.string(forKey: ownerKey(post)) != nil else { return nil }
    _ = try owner(post)
    let history = try await PostServer.tracking("history", postID: post.id)
    guard let context = post.modelContext, !post.isDeleted else { return nil }
    let changed = applyHistory(history, to: post)
    if history.remaining > 0 { try registerOwner(post) }
    try context.save()
    if changed { onChange() }
    return history
  }

  /// Section 6 refresh schedule based on post age.
  static func defaultRefreshInterval(forPostAge ageSeconds: TimeInterval) -> TimeInterval {
    let hours = ageSeconds / 3600
    if hours <= 24 { return 3600 }           // First 24 hours: every hour
    if hours <= 7 * 24 { return 6 * 3600 }   // Days 2-7: every 6 hours
    if hours <= 30 * 24 { return 24 * 3600 } // Days 8-30: daily
    return 7 * 24 * 3600                     // Older posts: weekly or manually
  }

  /// Refreshes metrics for a single published post, creating a new timestamped `MetricSnapshot` locally.
  /// Stores `lastRefreshAttemptedAt` separately from `lastRefreshSucceededAt` and respects metered budgets.
  @discardableResult
  func refresh(
    post: PublishedPost,
    account: PublishingAccount?,
    manual: Bool = false,
    expectedPrice: Int? = nil,
    consent: Bool = false
  ) async -> MetricSnapshot? {
    guard post.modelContext != nil, post.supportsAutomaticCollection else { return nil }
    // Medium one-off manual public refresh is allowed even while scheduled tracking is paused.
    guard !post.isTrackingPaused || (post.platform == .medium && manual) else { return nil }
    lastError = nil
    let now = Date.now
    post.lastRefreshAttemptedAt = now

    guard let account, account.platform == post.platform, account.id == post.accountID else {
      post.analyticsState = .unavailable
      lastError = "Account disconnected. Edit the post in Published to choose a connected \(post.platform.displayName) account."
      try? context.save()
      return nil
    }

    if post.platform != .medium {
      if account.analyticsPermission == .revoked {
        post.analyticsState = .revoked
        try? context.save()
        return nil
      }

      if account.analyticsPermission == .expired {
        post.analyticsState = .reconnectRequired
        try? context.save()
        return nil
      }

      guard account.analyticsPermission.canCollectAnalytics else {
        post.analyticsState = .unavailable
        try? context.save()
        return nil
      }
    }

    if !manual && !account.isSimulated && post.platform != .flowcyBlog {
      // Only cron is allowed to spend points automatically.
      var changed = false
      do {
        try await Self.sync(post) { changed = true }
        if changed { return post.latestSnapshot }
      } catch { lastError = error.localizedDescription }
      return nil
    }

    // Metered budget guard: stops automatic requests when configured limit is reached.
    if !manual && post.platform != .medium && !account.canAutoRefreshAnalytics {
      try? context.save()
      return nil
    }
    if account.isMetered && account.isBudgetExhausted && !manual {
      try? context.save()
      return nil
    }

    let hoursSincePublish = max(0, now.timeIntervalSince(post.publishedAt) / 3600)
    if !account.isSimulated {
      do { _ = try Self.owner(post) } catch { lastError = error.localizedDescription; return nil }
      guard post.modelContext != nil else { return nil }
    }
    guard let connector = registry.connector(for: post.platform) else { return nil }

    do {
      let outcome: AnalyticsFetchOutcome
      if post.platform == .medium && !account.isSimulated {
        guard let publicationKey = post.mediumMetadata?.publicationKey, !publicationKey.trimmed.isEmpty,
              post.mediumMetadata?.isVerifiedPublic == true else {
          lastError = "Automatic tracking requires a verified public Medium publication."
          return nil
        }
        guard consent, let price = expectedPrice else {
          lastError = "Confirm the point price before refreshing public Medium stats."
          return nil
        }
        let observation: PostServer.Observation = try await PostServer.observe(
          postID: post.id,
          remoteID: post.remotePostID,
          publishedAt: post.publishedAt,
          account: PublishingAccountSnapshot(account),
          expectedPrice: price,
          publicationKey: publicationKey,
          consent: true
        )
        outcome = AnalyticsFetchOutcome(
          metrics: observation.values,
          periodKind: .cumulative,
          remoteStatus: .live,
          analyticsState: .active,
          isProcessing: false,
          errorMessage: nil,
          capturedAt: Date(timeIntervalSince1970: observation.capturedAt),
          observationID: observation.observationID ?? UUID()
        )
      } else {
        outcome = try await connector.fetchAnalytics(
          postID: post.id,
          remotePostID: post.remotePostID,
          hoursSincePublish: hoursSincePublish,
          account: PublishingAccountSnapshot(account)
        )
      }

      if account.isMetered {
        account.monthlyRequestsUsed += 1
      }

      guard post.modelContext != nil, post.accountID == account.id else { return nil }
      post.remoteStatus = outcome.remoteStatus
      post.analyticsState = outcome.analyticsState
      if post.platform == .medium, var meta = post.mediumMetadata {
        meta.delayedNotice = nil
        post.mediumMetadata = meta
      }

      let captured = outcome.capturedAt ?? now
      if !account.isSimulated && post.platform != .flowcyBlog { try Self.registerOwner(post) }
      let snapshotID = outcome.observationID ?? UUID()
      if let existing = post.snapshots.first(where: { $0.id == snapshotID }) {
        try? context.save()
        return existing
      }
      let snapshot = MetricSnapshot(
        id: snapshotID,
        postID: post.id,
        capturedAt: captured,
        hoursSincePublish: hoursSincePublish,
        periodKind: outcome.periodKind,
        metrics: outcome.metrics,
        isGap: false,
        isProcessing: outcome.isProcessing
      )
      post.snapshots.append(snapshot)
      post.lastRefreshSucceededAt = captured
      let interval = Self.defaultRefreshInterval(forPostAge: now.timeIntervalSince(post.publishedAt))
      // A manual refresh doesn't move the server's schedule.
      if account.isSimulated || post.platform == .flowcyBlog {
        let auto = post.platform == .medium ? !post.isTrackingPaused : account.canAutoRefreshAnalytics
        post.nextRefreshAt = auto ? now.addingTimeInterval(interval) : nil
      }
      try? context.save()
      return snapshot
    } catch {
      guard post.modelContext != nil, post.accountID == account.id else { return nil }
      lastError = error.localizedDescription
      if let failure = error as? PostServer.Failure {
        if post.platform == .medium {
          // 503/502/422 RapidAPI errors must NEVER flip analyticsState to .reconnectRequired or remoteStatus to .deletedRemotely.
          if failure.status == 403 {
            post.analyticsState = .reconnectRequired
          } else {
            var meta = post.mediumMetadata ?? PublishedPost.MediumMetadata()
            meta.delayedNotice = failure.message
            post.mediumMetadata = meta
          }
          try? context.save()
          return nil
        }
        if failure.status == 403 { post.analyticsState = .reconnectRequired }
        if failure.status == 404 { post.remoteStatus = .deletedRemotely }
        try? context.save()
        return nil
      }
      // Preserve a gap record if an observation window was missed while attempted timestamp still advances.
      let gap = MetricSnapshot(
        postID: post.id,
        capturedAt: now,
        hoursSincePublish: hoursSincePublish,
        isGap: true
      )
      post.snapshots.append(gap)
      try? context.save()
      return gap
    }
  }

  /// Only tracking moves. The publishing attempt and Composer destination are historical records.
  func changeTrackingAccount(for post: PublishedPost, to account: PublishingAccount) async throws {
    let previousID = post.accountID
    func validate() throws {
      guard post.modelContext === context, !post.isDeleted, post.accountID == previousID,
            account.modelContext === context, !account.isDeleted, post.acceptsTrackingAccount(account) else {
        throw PublishedLinkError.invalidAccount
      }
    }
    try validate()
    guard previousID != account.id else { return }
    try context.save()
    // Scheduled refreshes are tied to the previous account.
    try await Self.stop(post)
    try validate()
    try context.transaction {
      post.accountID = account.id
      post.accountHandle = account.handle
      post.analyticsState = .active
      post.nextRefreshAt = nil
    }
  }

  /// The server refreshes a scheduled post this often.
  static let scheduledInterval: TimeInterval = 6 * 3600

  /// Refreshes the post by itself until the paid refreshes run out or the user stops. Demo accounts have nothing to schedule.
  func startTracking(_ post: PublishedPost, account: PublishingAccount, refreshes: Int = 0, price: Int = 0,
                     consent: Bool = false) async throws {
    if post.platform == .medium {
      guard post.supportsAutomaticCollection, post.mediumMetadata?.isVerifiedPublic == true else {
        throw PostServer.Failure(status: 422, message: "Server Tracking is only available for verified public Medium stories. Drafts and unlisted stories use free manual stats.")
      }
    }
    var next: Date?
    if account.isSimulated || post.platform == .flowcyBlog {
      next = .now.addingTimeInterval(Self.defaultRefreshInterval(forPostAge: Date.now.timeIntervalSince(post.publishedAt)))
    } else {
      try Self.registerOwner(post)
      if post.platform == .medium {
        guard consent, let publicationKey = post.mediumMetadata?.publicationKey else {
          throw PostServer.Failure(status: 400, message: "Confirm pricing and consent to start Medium public tracking.")
        }
        let history: PostServer.History = try await PostServer.observe(
          postID: post.id, remoteID: post.remotePostID, publishedAt: post.publishedAt,
          account: PublishingAccountSnapshot(account), schedule: refreshes, sixHourly: true,
          expectedPrice: price, publicationKey: publicationKey, consent: true)
        next = history.nextRefreshAt.map(Date.init(timeIntervalSince1970:)) ?? .now.addingTimeInterval(Self.scheduledInterval)
      } else {
        let history: PostServer.History = try await PostServer.observe(
          postID: post.id, remoteID: post.remotePostID, publishedAt: post.publishedAt, account: PublishingAccountSnapshot(account),
          schedule: refreshes, sixHourly: true, expectedPrice: price)
        next = history.nextRefreshAt.map(Date.init(timeIntervalSince1970:)) ?? .now.addingTimeInterval(Self.scheduledInterval)
      }
    }
    guard post.modelContext === context, !post.isDeleted, post.accountID == account.id else { return }
    post.trackingPausedByUser = false
    post.nextRefreshAt = next
    if post.platform == .medium, var meta = post.mediumMetadata {
      meta.delayedNotice = nil
      post.mediumMetadata = meta
    }
    try context.save()
  }

  /// Paused posts keep their history but collect nothing. A resumed post stays active until paused again.
  func setTrackingPaused(_ paused: Bool, for post: PublishedPost) throws {
    guard post.modelContext === context, post.canPauseTracking else { return }
    try context.save()
    try context.transaction {
      post.trackingPausedByUser = paused
      post.nextRefreshAt = nil
    }
  }

  /// Refreshes all due posts for eligible accounts while respecting request budgets and schedule intervals.
  func refreshDuePosts(posts: [PublishedPost], accounts: [PublishingAccount], manual: Bool = false) async -> Int {
    let accountByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
    refreshedPosts = []
    lastError = nil
    var firstError: String?
    for post in posts where post.modelContext != nil && !post.isTrackingPaused {
      let account = post.accountID.flatMap { accountByID[$0] }
      if !manual {
        guard let account, account.canAutoRefreshAnalytics else { continue }
        if let next = post.nextRefreshAt, next > .now { continue }
      }
      if let snapshot = await refresh(post: post, account: account, manual: manual), !snapshot.isGap, !snapshot.isProcessing {
        refreshedPosts.append(post)
      }
      firstError = firstError ?? lastError
    }
    lastError = firstError
    return refreshedPosts.count
  }

  /// Seeds illustrative accounts and multi-day performance history for demo sessions.
  static func seedDemoDataIfNeeded(in context: ModelContext) {
    let existingAccounts = (try? context.fetch(FetchDescriptor<PublishingAccount>())) ?? []
    guard existingAccounts.isEmpty else { return }

    let xAccount = PublishingAccount(
      platform: .x, handle: "@finetext", displayName: "FineText", accountKind: "Brand",
      publishingPermission: .direct, analyticsPermission: .active, refreshPolicy: .interval6h, isSimulated: true
    )
    xAccount.alias = "Brand"
    let personalX = PublishingAccount(
      platform: .x, handle: "@alexwrites", displayName: "Alex Chen", alias: "Personal",
      accountKind: "Creator", isSimulated: true
    )
    xAccount.monthlyRequestBudget = 500
    xAccount.monthlyRequestsUsed = 84

    let threadsAccount = PublishingAccount(
      platform: .threads, handle: "@finetext", displayName: "FineText", accountKind: "Creator",
      publishingPermission: .direct, analyticsPermission: .active, refreshPolicy: .auto, isSimulated: true
    )
    let instagramAccount = PublishingAccount(
      platform: .instagram, handle: "@finetext Pro", displayName: "FineText Studio", accountKind: "Professional",
      publishingPermission: .direct, analyticsPermission: .expired, refreshPolicy: .off, isSimulated: true
    )
    let facebookAccount = PublishingAccount(
      platform: .facebook, handle: "FineText Page", displayName: "FineText Page", accountKind: "Managed Page",
      publishingPermission: .direct, analyticsPermission: .active, refreshPolicy: .auto, isSimulated: true
    )
    let linkedinAccount = PublishingAccount(
      platform: .linkedin, handle: "Alex Chen", displayName: "Alex Chen", accountKind: "Member",
      publishingPermission: .direct, analyticsPermission: .noAccess, refreshPolicy: .off, isSimulated: true
    )
    let youtubeAccount = PublishingAccount(
      platform: .youtube, handle: "FineText TV", displayName: "FineText TV", accountKind: "Channel",
      publishingPermission: .direct, analyticsPermission: .active, refreshPolicy: .auto, isSimulated: true
    )
    let tiktokAccount = PublishingAccount(
      platform: .tiktok, handle: "@finetext", displayName: "FineText", accountKind: "Creator",
      publishingPermission: .exportOnly, analyticsPermission: .pending, refreshPolicy: .off, isSimulated: true
    )
    let mediumAccount = PublishingAccount(
      platform: .medium, handle: "@alexwrites", displayName: "Alex Chen", alias: "Engineering Blog",
      accountKind: "Author", remoteAccountID: "demo_medium_author_1",
      grantedScopes: ["basicProfile", "publishPost"],
      publishingPermission: .direct, analyticsPermission: .noAccess, refreshPolicy: .off, isSimulated: true
    )

    let allAccounts = [xAccount, personalX, threadsAccount, instagramAccount, facebookAccount, linkedinAccount, youtubeAccount, tiktokAccount, mediumAccount]
    allAccounts.forEach { context.insert($0) }

    // Seed illustrative PublishedPosts across X (short vs long openings for Insights), LinkedIn, Instagram, YouTube
    let now = Date.now
    let xSamples: [(title: String, caption: String, daysAgo: Double, imp: Int, likes: Int, replies: Int, reposts: Int, quotes: Int, lang: String, timing: TranslationTiming, hasGap: Bool)] = [
      ("FineText launch", "FineText flows are live today. Turn one draft into localized posts across platforms.", 4, 8420, 398, 51, 46, 0, "ja", .translateFirst, true),
      ("Reusable multilingual flows", "Write once, translate early. Keep terminology consistent across every platform branch.", 6, 7150, 312, 68, 39, 4, "ja", .translateFirst, false),
      ("Film Studio recovery", "Cloud video timed out? Check status and resume without generating twice.", 8, 6340, 274, 59, 31, 2, "en", .none, false),
      ("Local privacy insights", "Analyze your posts on Mac. Cloud models always ask before seeing your captions.", 10, 5890, 251, 56, 28, 3, "en", .none, false),
      ("Platform-native previews", "Preview X, LinkedIn, and YouTube side by side before anything publishes.", 12, 6120, 260, 58, 25, 1, "ja", .translateFirst, false),
      ("Fact-check warnings", "Unsupported numbers get flagged early and stay visible after every rewrite.", 15, 5400, 210, 48, 22, 0, "en", .none, false),
      ("One draft, three channels", "Ship faster without repeating work. Saved flows remember your exact steps.", 18, 6900, 295, 64, 34, 5, "en", .none, false),
      // Longer opening sentences (> 12 words) with lower reply rates for realistic comparative insights
      ("Quarterly product roadmap notes", "In this comprehensive update we wanted to take a moment to walk everyone through our upcoming quarterly product roadmap and engineering milestones across every component.", 5, 6200, 185, 24, 18, 1, "en", .none, false),
      ("Workflow architecture deep dive", "Today we are excited to share an in-depth technical overview explaining how our directed acyclic workflow graph schedules independent content branches on macOS.", 9, 5700, 162, 23, 15, 0, "ja", .rewriteFirst, false),
      ("Localization pipeline update", "After testing several different approaches to multilingual publishing over the past month, we have updated how FineText handles terminology during post localization.", 13, 5100, 148, 21, 14, 0, "ja", .rewriteFirst, false),
      ("Media asset library release", "Whenever you generate or import images, narration, and background music during a campaign, FineText now copies every file into a managed local library.", 16, 4850, 139, 19, 12, 0, "en", .none, false),
      ("Publishing reliability overview", "Because social platform APIs can time out during uploads or expire OAuth tokens mid-batch, we built durable pre-submission receipts to prevent accidental duplicates.", 20, 5300, 154, 22, 16, 1, "en", .none, false),
    ]

    for (idx, sample) in xSamples.enumerated() {
      let publishedAt = now.addingTimeInterval(-sample.daysAgo * 86400)
      let post = PublishedPost(
        platform: .x,
        accountID: xAccount.id,
        accountHandle: xAccount.handle,
        workflowName: "Multilingual Launch",
        workflowVersionNumber: 2,
        translationTiming: sample.timing,
        languageCode: sample.lang,
        mediaKindRaw: "image",
        title: sample.title,
        caption: sample.caption,
        publishedURL: "https://x.com/finetext/status/demo_\(idx + 1)",
        remotePostID: "demo_x_\(idx + 1)",
        publishedAt: publishedAt,
        analyticsState: .active
      )
      post.lastRefreshAttemptedAt = now.addingTimeInterval(-720)
      post.lastRefreshSucceededAt = now.addingTimeInterval(-720)
      post.nextRefreshAt = now.addingTimeInterval(6 * 3600)
      context.insert(post)

      // Multi-point local snapshots (1h, 6h, 24h, optional missed gap on Day 2, Day 3, Day 4)
      let points: [(hours: Double, frac: Double, gap: Bool)] = [
        (1, 0.08, false),
        (6, 0.24, false),
        (24, 0.57, false),
        (48, 0.74, sample.hasGap),
        (72, 0.86, false),
        (96, 1.0, false),
      ]
      for pt in points {
        if pt.gap {
          let gapSnap = MetricSnapshot(postID: post.id, capturedAt: publishedAt.addingTimeInterval(pt.hours * 3600), hoursSincePublish: pt.hours, isGap: true)
          post.snapshots.append(gapSnap)
        } else {
          let snap = MetricSnapshot(
            postID: post.id,
            capturedAt: publishedAt.addingTimeInterval(pt.hours * 3600),
            hoursSincePublish: pt.hours,
            periodKind: .cumulative,
            metrics: [
              .impressions: Int(Double(sample.imp) * pt.frac),
              .likes: Int(Double(sample.likes) * pt.frac),
              .replies: Int(Double(sample.replies) * pt.frac),
              .reposts: Int(Double(sample.reposts) * pt.frac),
              .quotes: idx == 0 ? 0 : Int(Double(sample.quotes) * pt.frac),
              .saves: nil, // Unavailable -> "—"
            ]
          )
          post.snapshots.append(snap)
        }
      }
    }

    // Two X posts with missing 24h observations (demonstrates transparent exclusions in Insights)
    for idx in 1...2 {
      let post = PublishedPost(
        platform: .x,
        accountID: xAccount.id,
        accountHandle: xAccount.handle,
        workflowName: "Quick Social Post",
        workflowVersionNumber: 4,
        translationTiming: .none,
        languageCode: "en",
        mediaKindRaw: "text",
        title: "Quick release tip #\(idx)",
        caption: "Short tip for faster editing. Try keyboard shortcuts in the menu bar.",
        publishedURL: "https://x.com/finetext/status/gap_\(idx)",
        remotePostID: "demo_x_gap_\(idx)",
        publishedAt: now.addingTimeInterval(-Double(idx + 2) * 86400),
        analyticsState: .active
      )
      context.insert(post)
      post.snapshots.append(MetricSnapshot(postID: post.id, capturedAt: post.publishedAt.addingTimeInterval(24 * 3600), hoursSincePublish: 24, isGap: true))
    }

    // LinkedIn post without analytics access
    let liPost = PublishedPost(
      platform: .linkedin,
      accountID: linkedinAccount.id,
      accountHandle: linkedinAccount.handle,
      workflowName: "Multilingual Launch",
      workflowVersionNumber: 2,
      translationTiming: .translateFirst,
      languageCode: "ja",
      mediaKindRaw: "image",
      title: "Product update",
      caption: "Introducing reusable FineText workflows for distributed product teams.",
      publishedURL: "https://www.linkedin.com/feed/update/demo_li_1/",
      remotePostID: "demo_li_1",
      publishedAt: now.addingTimeInterval(-3 * 86400),
      analyticsState: .unavailable
    )
    context.insert(liPost)

    // Instagram post with expired analytics access
    let igPost = PublishedPost(
      platform: .instagram,
      accountID: instagramAccount.id,
      accountHandle: instagramAccount.handle,
      workflowName: "Visual Announcement",
      workflowVersionNumber: 1,
      translationTiming: .none,
      languageCode: "en",
      mediaKindRaw: "image",
      title: "Studio carousel launch",
      caption: "A closer look at FineText's three-column desktop workspace.",
      publishedURL: "https://www.instagram.com/p/demo_ig_1/",
      remotePostID: "demo_ig_1",
      publishedAt: now.addingTimeInterval(-5 * 86400),
      analyticsState: .reconnectRequired
    )
    context.insert(igPost)

    // YouTube video post with active analytics
    let ytPost = PublishedPost(
      platform: .youtube,
      accountID: youtubeAccount.id,
      accountHandle: youtubeAccount.handle,
      workflowName: "Short Video",
      workflowVersionNumber: 3,
      translationTiming: .translateFirst,
      languageCode: "ja",
      mediaKindRaw: "video",
      title: "FineText Flows Walkthrough (60s)",
      caption: "See how FineText turns one draft into localized X, LinkedIn, and YouTube posts.",
      publishedURL: "https://www.youtube.com/watch?v=demo_yt_1",
      remotePostID: "demo_yt_1",
      publishedAt: now.addingTimeInterval(-7 * 86400),
      analyticsState: .active
    )
    ytPost.lastRefreshSucceededAt = now.addingTimeInterval(-1800)
    context.insert(ytPost)
    for (hrs, views) in [(1.0, 410), (6.0, 1480), (24.0, 4920), (72.0, 8950), (144.0, 12400)] {
      ytPost.snapshots.append(
        MetricSnapshot(
          postID: ytPost.id,
          capturedAt: ytPost.publishedAt.addingTimeInterval(hrs * 3600),
          hoursSincePublish: hrs,
          periodKind: .cumulative,
          metrics: [.views: views, .likes: views / 14, .comments: views / 110, .watchTimeSeconds: views * 46]
        )
      )
    }

    // Medium demo stories: (1) hybrid mixed-timestamp manual Views/Reads + automatic Claps/Responses,
    // (2) complete same-observation manual snapshot, (3) Medium draft story (manual-only).
    let mediumHybrid = PublishedPost(
      platform: .medium,
      accountID: mediumAccount.id,
      accountHandle: mediumAccount.handle,
      workflowName: "Multilingual Launch",
      workflowVersionNumber: 2,
      translationTiming: .none,
      languageCode: "en",
      mediaKindRaw: "text",
      title: "How We Built Reusable AI Writing Flows",
      caption: "# How We Built Reusable AI Writing Flows\n\nTurning one draft into localized posts across social channels and long-form stories without losing factual accuracy.",
      publishedURL: "https://medium.com/@alexwrites/how-we-built-reusable-ai-writing-flows-a1b2c3d4e5f6",
      remotePostID: "demo_medium_a1b2c3d4e5f6",
      publishedAt: now.addingTimeInterval(-4 * 86400),
      analyticsState: .active
    )
    mediumHybrid.trackingPausedByUser = false
    mediumHybrid.lastRefreshSucceededAt = now.addingTimeInterval(-1200)
    mediumHybrid.nextRefreshAt = now.addingTimeInterval(6 * 3600)
    context.insert(mediumHybrid)
    mediumHybrid.mediumMetadata = PublishedPost.MediumMetadata(
      publicationKey: UUID().uuidString,
      publishStatus: "public",
      delayedNotice: nil
    )
    let m1 = MetricSnapshot(
      postID: mediumHybrid.id,
      capturedAt: mediumHybrid.publishedAt.addingTimeInterval(24 * 3600),
      hoursSincePublish: 24,
      metrics: [.views: 420, .reads: 189]
    )
    m1.manualEntryID = m1.id
    let a1 = MetricSnapshot(
      postID: mediumHybrid.id,
      capturedAt: mediumHybrid.publishedAt.addingTimeInterval(48 * 3600),
      hoursSincePublish: 48,
      metrics: [.claps: 96, .comments: 6]
    )
    let m2 = MetricSnapshot(
      postID: mediumHybrid.id,
      capturedAt: mediumHybrid.publishedAt.addingTimeInterval(72 * 3600),
      hoursSincePublish: 72,
      metrics: [.views: 1280, .reads: 576]
    )
    m2.manualEntryID = m2.id
    let a2 = MetricSnapshot(
      postID: mediumHybrid.id,
      capturedAt: mediumHybrid.publishedAt.addingTimeInterval(90 * 3600),
      hoursSincePublish: 90,
      metrics: [.claps: 284, .comments: 14]
    )
    mediumHybrid.snapshots.append(contentsOf: [m1, a1, m2, a2])

    let mediumComplete = PublishedPost(
      platform: .medium,
      accountID: mediumAccount.id,
      accountHandle: mediumAccount.handle,
      workflowName: "Editorial Essay",
      workflowVersionNumber: 1,
      translationTiming: .none,
      languageCode: "en",
      mediaKindRaw: "text",
      title: "Local-First Publishing Receipts Explained",
      caption: "# Local-First Publishing Receipts Explained\n\nWhy durable pre-submission receipts and idempotency keys stop duplicate social posts when Wi-Fi drops.",
      publishedURL: "https://medium.com/@alexwrites/local-first-publishing-receipts-explained-f6e5d4c3b2a1",
      remotePostID: "demo_medium_f6e5d4c3b2a1",
      publishedAt: now.addingTimeInterval(-6 * 86400),
      analyticsState: .unavailable
    )
    mediumComplete.trackingPausedByUser = true
    context.insert(mediumComplete)
    mediumComplete.mediumMetadata = PublishedPost.MediumMetadata(
      publicationKey: UUID().uuidString,
      publishStatus: "public",
      delayedNotice: nil
    )
    let mc1 = MetricSnapshot(
      postID: mediumComplete.id,
      capturedAt: mediumComplete.publishedAt.addingTimeInterval(48 * 3600),
      hoursSincePublish: 48,
      metrics: [.views: 840, .reads: 378, .claps: 142, .comments: 11]
    )
    mc1.manualEntryID = mc1.id
    mediumComplete.snapshots.append(mc1)

    let mediumDraft = PublishedPost(
      platform: .medium,
      accountID: mediumAccount.id,
      accountHandle: mediumAccount.handle,
      workflowName: "Editorial Essay",
      workflowVersionNumber: 1,
      translationTiming: .none,
      languageCode: "en",
      mediaKindRaw: "text",
      title: "Notes on Swift 6 Concurrency in Desktop Apps",
      caption: "# Notes on Swift 6 Concurrency in Desktop Apps\n\nA working draft pushed to Medium for final proofreading before publishing.",
      publishedURL: "https://medium.com/@alexwrites/notes-on-swift-6-concurrency-112233445566",
      remotePostID: "demo_medium_112233445566",
      publishedAt: now.addingTimeInterval(-1 * 86400),
      analyticsState: .unavailable
    )
    mediumDraft.trackingPausedByUser = true
    context.insert(mediumDraft)
    mediumDraft.mediumMetadata = PublishedPost.MediumMetadata(
      publicationKey: UUID().uuidString,
      publishStatus: "draft",
      delayedNotice: nil
    )

    try? context.save()
  }
}
