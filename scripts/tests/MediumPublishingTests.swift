import Foundation
import SwiftData

/// Isolated failing Medium connector used to verify 503/422 RapidAPI failures never corrupt account/post state.
private struct FailingMediumConnector: PublishingConnector {
  let platform: PublishingPlatform = .medium
  let status: Int
  let message: String

  var capabilities: ConnectorCapabilities { MediumPublishingConnector().capabilities }

  func validate(composition: PlatformCompositionSnapshot, mediaAssets: [MediaAssetSnapshot], account: PublishingAccountSnapshot?) -> [CompositionValidationIssue] {
    MediumPublishingConnector().validate(composition: composition, mediaAssets: mediaAssets, account: account)
  }

  func publish(composition: PlatformCompositionSnapshot, mediaAssets: [MediaAssetSnapshot], account: PublishingAccountSnapshot, idempotencyKey: String) async throws -> PublishOutcome {
    try await MediumPublishingConnector().publish(composition: composition, mediaAssets: mediaAssets, account: account, idempotencyKey: idempotencyKey)
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    try await MediumPublishingConnector().checkStatus(attemptID: attemptID, idempotencyKey: idempotencyKey, remotePostID: remotePostID, account: account)
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    throw PostServer.Failure(status: status, message: message)
  }
}

enum MediumPublishingTests {
  @MainActor static func run(in directory: URL) async throws {
    let storeURL = directory.appending(path: "medium-tests.store")
    let container = StudioPersistence.makeContainer(url: storeURL).container
    let context = container.mainContext

    // 1. Platform labels, Flowcy Blog .reads preservation, and Medium "Responses" display label
    precondition(MetricKey.nativeKeys(for: .flowcyBlog).contains(.reads))
    precondition(MetricKey.comments.displayName == "Comments")
    precondition(MetricKey.comments.displayName(for: .youtube) == "Comments")
    precondition(MetricKey.comments.displayName(for: .linkedin) == "Comments")
    precondition(MetricKey.comments.displayName(for: .medium) == "Responses")
    precondition(MetricKey.nativeKeys(for: .medium) == [.views, .reads, .claps, .comments])
    precondition(PublishingPlatform.medium.textFormat == .markdown)
    precondition(PublishingPlatform.medium.supportsBrowserShare)
    precondition(PublishingPlatform.medium.usesTitle)
    precondition(PublishingPlatform.medium.textLabel == "Markdown")

    // 2. PublishedLink URL parsing across medium.com, subdomains, custom domains, and negative rejections
    let positiveLinks: [(String, String?)] = [
      ("https://medium.com/@user/my-post-67fa62fc197b", "67fa62fc197b"),
      ("https://medium.com/@user/67fa62fc197b", "67fa62fc197b"),
      ("https://medium.com/p/67fa62fc197b?source=friends_link", "67fa62fc197b"),
      ("https://medium.com/towards-data-science/my-post-67fa62fc197b/", "67fa62fc197b"),
      ("https://alex.medium.com/my-post-67fa62fc197b", "67fa62fc197b"),
      ("https://blog.example.com/my-post-67fa62fc197b", "67fa62fc197b"),
      ("https://blog.example.com/my-post-67FA62FC197B", "67fa62fc197b"),
      ("https://blog.example.com/custom-story-no-hex", nil),
    ]
    for (raw, expectedID) in positiveLinks {
      let parsed = PublishedLink(raw, platform: .medium)
      precondition(parsed != nil, "Expected valid Medium link for \(raw)")
      precondition(parsed?.remoteID == expectedID, "Expected \(String(describing: expectedID)) for \(raw), got \(String(describing: parsed?.remoteID))")
    }
    let negativeLinks = [
      "https://medium.com/p/67fa62fc197b/edit",
      "https://medium.com/@user",
      "https://medium.com/me/stats",
      "https://medium.com/tag/swift",
      "https://medium.com/new-story",
      "http://medium.com/@user/my-post-67fa62fc197b",
    ]
    for bad in negativeLinks {
      precondition(PublishedLink(bad, platform: .medium) == nil, "Expected nil for invalid Medium link \(bad)")
    }
    precondition(PublishedLink("https://blog.example.com/custom-story", platform: .medium, apiID: "67FA62FC197B")?.remoteID == "67fa62fc197b")
    precondition(PublishedLink("https://blog.example.com/custom-story", platform: .medium, apiID: "not-hex!") == nil)

    // 3. Connector validation, browser share plan, publishing idempotency, and duplicate prevention
    let connector = MediumPublishingConnector()
    let account = PublishingAccount(
      platform: .medium,
      handle: "@alexwrites",
      displayName: "Alex Chen",
      accountKind: "Author",
      remoteAccountID: "author_1",
      grantedScopes: ["basicProfile", "publishPost"],
      publishingPermission: .direct,
      analyticsPermission: .noAccess,
      isSimulated: true
    )
    context.insert(account)
    let accountSnap = PublishingAccountSnapshot(account)

    let draft = ContentDraft(title: "Medium Launch", originalText: "Launch draft body")
    context.insert(draft)

    let comp = PlatformComposition(
      draftID: draft.id,
      platform: .medium,
      title: "Reusable AI Flows",
      caption: "# Reusable AI Flows\n\nDetailed story body."
    )
    comp.hashtags = ["swift", "ai", "writing", "macos", "productivity", "extra-sixth-tag"]
    comp.visibility = .publicPost
    context.insert(comp)
    try context.save()

    let issues = connector.validate(composition: PlatformCompositionSnapshot(comp), mediaAssets: [], account: accountSnap)
    precondition(!issues.contains { $0.severity == .blocker })
    precondition(issues.contains { $0.severity == .warning && $0.code == "tags_limit" })
    precondition(issues.contains { $0.severity == .info && $0.code == "medium_analytics" })

    // Video attachment is blocked
    let videoModel = MediaAsset(kind: .video, title: "clip.mp4", relativeFilePath: "clip.mp4", mimeType: "video/mp4", source: .imported)
    let videoSnap = MediaAssetSnapshot(videoModel, directory: directory)
    let videoIssues = connector.validate(composition: PlatformCompositionSnapshot(comp), mediaAssets: [videoSnap], account: accountSnap)
    precondition(videoIssues.contains { $0.severity == .blocker && $0.code == "video_unsupported" })

    // Browser share copies Markdown and opens medium.com/new-story
    let sharePlan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(comp))
    precondition(sharePlan?.url.absoluteString == "https://medium.com/new-story")
    precondition(sharePlan?.copiesTextToClipboard == true)

    // Publish once + idempotent duplicate protection
    let service = PublishingService(context: context, mediaDirectory: directory)
    let firstPublish = try await service.publish(
      composition: comp, mediaAssets: [], account: account,
      workflowName: "Editorial", workflowVersionNumber: 1, storageHealth: .persistent
    )
    precondition(firstPublish.attempt.state == .published)
    guard let publishedPost = firstPublish.post else { preconditionFailure("Expected PublishedPost for Medium") }
    precondition(comp.isLockedAfterPublish)
    precondition(publishedPost.mediumPublishStatus == "public")
    precondition(publishedPost.supportsAutomaticCollection)
    precondition(publishedPost.supportsManualMetrics)

    // Publishing same locked revision again returns existing post without creating a duplicate
    let duplicatePublish = try await service.publish(
      composition: comp, mediaAssets: [], account: account,
      workflowName: "Editorial", workflowVersionNumber: 1, storageHealth: .persistent
    )
    precondition(duplicatePublish.post?.id == publishedPost.id)
    precondition(service.fetchAttempts(for: comp.id).count == 1)

    // Draft story: visibility == .privatePost -> publishStatus "draft", Server Tracking guarded upfront
    let draftComp = PlatformComposition(
      draftID: draft.id, platform: .medium, title: "Internal Draft", caption: "Draft body"
    )
    draftComp.visibility = .privatePost
    context.insert(draftComp)
    let draftResult = try await service.publish(
      composition: draftComp, mediaAssets: [], account: account,
      workflowName: "Editorial", workflowVersionNumber: 1, storageHealth: .persistent
    )
    guard let draftPost = draftResult.post else { preconditionFailure("Expected draft PublishedPost") }
    precondition(draftPost.mediumPublishStatus == "draft")
    precondition(!draftPost.supportsAutomaticCollection)
    precondition(draftPost.trackingStatus(account: account) == .manualOnly)
    let perf = PerformanceTrackingService(context: context)
    var draftTrackingBlocked = false
    do {
      try await perf.startTracking(draftPost, account: account, refreshes: 4, price: 1, consent: true)
    } catch {
      draftTrackingBlocked = true
    }
    precondition(draftTrackingBlocked, "Draft Server Tracking must be guarded upfront")

    // 4. Hybrid manual Views/Reads + automatic Claps/Responses resolution across Published, Insights, and Reports
    let t0 = publishedPost.publishedAt
    let t1 = t0.addingTimeInterval(3600)
    let t2 = t0.addingTimeInterval(7200)
    let t3 = t0.addingTimeInterval(10800)

    let manualEntryID = UUID()
    try service.recordMetrics([.views: 100, .reads: 40], for: publishedPost, capturedAt: t1, entryID: manualEntryID, observationID: manualEntryID)

    let auto1ID = UUID()
    let auto1 = MetricSnapshot(id: auto1ID, postID: publishedPost.id, capturedAt: t2, hoursSincePublish: 2, metrics: [.claps: 12, .comments: 3])
    publishedPost.snapshots.append(auto1)
    try context.save()

    // Automatic snapshots are read-only; manual snapshots remain editable even when views is absent
    precondition(!publishedPost.canEditCount(auto1))
    let manualSnap = publishedPost.snapshots.first { $0.manualEntryID == manualEntryID }!
    precondition(publishedPost.canEditCount(manualSnap))

    let res1 = publishedPost.resolvedMediumStats()
    precondition(res1.value(for: .views) == 100)
    precondition(res1.value(for: .reads) == 40)
    precondition(res1.value(for: .claps) == 12)
    precondition(res1.value(for: .comments) == 3)
    precondition(res1.interactions == 15)
    precondition(abs((res1.readRatio ?? 0) - 0.40) < 0.0001)
    precondition(res1.engagementRate == nil, "Mixed-time Engagement Rate must be omitted")
    precondition(res1.replyRate == nil, "Mixed-time Reply Rate must be omitted")

    // Insights & PostReportFacts agree with resolver
    let dataset1 = InsightDataset([publishedPost])
    let scope = InsightScope(days: 30, platform: .medium)
    precondition(dataset1.run(InsightQuery(.audience), scope: scope, now: t3).value == 100)
    precondition(dataset1.run(InsightQuery(.reads), scope: scope, now: t3).value == 40)
    precondition(dataset1.run(InsightQuery(.claps), scope: scope, now: t3).value == 12)
    precondition(dataset1.run(InsightQuery(.interactions), scope: scope, now: t3).value == 15)
    precondition(abs((dataset1.run(InsightQuery(.readRatio), scope: scope, now: t3).value ?? 0) - 0.40) < 0.0001)
    precondition(dataset1.run(InsightQuery(.engagementRate), scope: scope, now: t3).value == nil)

    let facts1 = PostReportFacts(postID: publishedPost.id, data: dataset1)!
    precondition(facts1.values["latest.views"]?.numberValue == 100)
    precondition(facts1.values["latest.reads"]?.numberValue == 40)
    precondition(facts1.values["latest.claps"]?.numberValue == 12)
    precondition(facts1.values["latest.comments"]?.numberValue == 3)
    precondition(abs((facts1.values["latest.readRatio"]?.numberValue ?? 0) - 0.40) < 0.0001)
    precondition(facts1.values["latest.engagementRate"] == nil)

    // 5. Second automatic observation replaces cumulative Claps/Responses without changing original manual timestamp
    let auto2ID = UUID()
    let auto2 = MetricSnapshot(id: auto2ID, postID: publishedPost.id, capturedAt: t3, hoursSincePublish: 3, metrics: [.claps: 20, .comments: 5])
    publishedPost.snapshots.append(auto2)
    try context.save()

    let res2 = publishedPost.resolvedMediumStats()
    precondition(res2.value(for: .claps) == 20 && res2.value(for: .comments) == 5)
    precondition(res2.measurement(for: .views)?.capturedAt == t1 && res2.measurement(for: .views)?.source == .manual)
    precondition(res2.measurement(for: .claps)?.capturedAt == t3 && res2.measurement(for: .claps)?.source == .automatic)
    precondition(res2.engagementRate == nil)

    // 6. Correct earlier manual entry, replay history twice (idempotent, zero duplicates, preserves timestamps, rebuilds facts)
    try service.recordMetrics([.views: 200, .reads: 100], for: publishedPost, capturedAt: t1, entryID: manualEntryID, correcting: manualSnap)
    let replayHistory = PostServer.History(
      snapshots: [
        PostServer.Observation(observationID: manualEntryID, capturedAt: t1.timeIntervalSince1970, manualEntryID: manualEntryID, source: "manual", metrics: ["views": 200, "reads": 100]),
        PostServer.Observation(observationID: auto2ID, capturedAt: t3.timeIntervalSince1970, manualEntryID: nil, source: "medium2", metrics: ["claps": 20, "comments": 5]),
      ],
      remaining: 1,
      expiresAt: nil,
      nextRefreshAt: nil
    )
    let countBeforeReplay = publishedPost.snapshots.count
    PerformanceTrackingService.applyHistory(replayHistory, to: publishedPost)
    PerformanceTrackingService.applyHistory(replayHistory, to: publishedPost)
    precondition(publishedPost.snapshots.count == countBeforeReplay, "Double history replay must produce zero duplicates")
    let resAfterCorrect = publishedPost.resolvedMediumStats()
    precondition(resAfterCorrect.value(for: .views) == 200 && resAfterCorrect.value(for: .reads) == 100)
    precondition(resAfterCorrect.measurement(for: .views)?.capturedAt == t1)
    precondition(abs((resAfterCorrect.readRatio ?? 0) - 0.50) < 0.0001)
    let factsAfterCorrect = PostReportFacts(postID: publishedPost.id, data: InsightDataset([publishedPost]))!
    precondition(factsAfterCorrect.values["latest.views"]?.numberValue == 200)
    precondition(abs((factsAfterCorrect.values["latest.readRatio"]?.numberValue ?? 0) - 0.50) < 0.0001)
    let draftFactsAfterCorrect = PostReportFacts(draftID: draft.id, posts: [publishedPost])!
    precondition(draftFactsAfterCorrect.values["latest.p1.views"]?.numberValue == 200)
    precondition(abs((draftFactsAfterCorrect.values["latest.p1.readRatio"]?.numberValue ?? 0) - 0.50) < 0.0001)

    // 7. Single complete observation -> 40% Read Ratio & 15% Engagement Rate; explicit 0 preserved; missing -> nil
    let completePost = PublishedPost(
      draftID: draft.id, platform: .medium, accountID: account.id, accountHandle: account.handle,
      title: "Complete Stats Story", caption: "Body",
      publishedURL: "https://medium.com/@alexwrites/complete-a1b2c3d4e5f6",
      remotePostID: "a1b2c3d4e5f6", publishedAt: t0, analyticsState: .unavailable
    )
    context.insert(completePost)
    try service.recordMetrics([.views: 100, .reads: 40, .claps: 12, .comments: 3], for: completePost, capturedAt: t1)
    let completeRes = completePost.resolvedMediumStats()
    precondition(abs((completeRes.readRatio ?? 0) - 0.40) < 0.0001)
    precondition(abs((completeRes.engagementRate ?? 0) - 0.15) < 0.0001)
    precondition(abs((completeRes.replyRate ?? 0) - 0.03) < 0.0001)

    let zeroPost = PublishedPost(
      platform: .medium, accountHandle: "Browser", title: "Zero Story", caption: "Body",
      publishedURL: "https://medium.com/@alexwrites/zero-001122334455",
      remotePostID: "001122334455", publishedAt: t0, analyticsState: .unavailable
    )
    context.insert(zeroPost)
    try service.recordMetrics([.views: 0, .claps: 0], for: zeroPost, capturedAt: t1)
    let zeroRes = zeroPost.resolvedMediumStats()
    precondition(zeroRes.value(for: .views) == 0 && zeroRes.value(for: .claps) == 0)
    precondition(zeroRes.value(for: .reads) == nil && zeroRes.value(for: .comments) == nil)
    precondition(zeroRes.readRatio == nil && zeroRes.engagementRate == nil)

    // 8. Two distinct observations with IDENTICAL timestamps stay separate & cannot combine for Engagement Rate;
    //    deterministic manual-over-automatic tie ordering for same metric.
    let sameTimePost = PublishedPost(
      platform: .medium, accountHandle: "@alexwrites", title: "Same Time Story", caption: "Body",
      publishedURL: "https://medium.com/@alexwrites/same-time-998877665544",
      remotePostID: "998877665544", publishedAt: t0, analyticsState: .unavailable
    )
    context.insert(sameTimePost)
    let obsManualID = UUID()
    let obsAutoID = UUID()
    let sameTimeHistory = PostServer.History(
      snapshots: [
        PostServer.Observation(observationID: obsManualID, capturedAt: t2.timeIntervalSince1970, manualEntryID: obsManualID, source: "manual", metrics: ["views": 100, "reads": 40, "claps": 30]),
        PostServer.Observation(observationID: obsAutoID, capturedAt: t2.timeIntervalSince1970, manualEntryID: nil, source: "medium2", metrics: ["claps": 20, "comments": 5]),
      ],
      remaining: 0, expiresAt: nil, nextRefreshAt: nil
    )
    PerformanceTrackingService.applyHistory(sameTimeHistory, to: sameTimePost)
    PerformanceTrackingService.applyHistory(sameTimeHistory, to: sameTimePost)
    precondition(sameTimePost.snapshots.count == 2, "Identical-timestamp distinct observations must remain separate")
    let tieRes = sameTimePost.resolvedMediumStats()
    precondition(tieRes.value(for: .claps) == 30 && tieRes.measurement(for: .claps)?.source == .manual, "Manual must win ties over automatic")
    precondition(tieRes.value(for: .comments) == 5 && tieRes.measurement(for: .comments)?.source == .automatic)
    precondition(abs((tieRes.readRatio ?? 0) - 0.40) < 0.0001)
    precondition(tieRes.engagementRate == nil, "Distinct observations with identical timestamps must not produce combined engagement rate")
    precondition(tieRes.replyRate == nil, "Distinct observations with identical timestamps must not produce combined reply rate")

    // 9. Browser-linked Medium story stays manual-only even with connected Medium account until verified receipt is restored
    let browserComp = PlatformComposition(draftID: draft.id, platform: .medium, title: "Browser Story", caption: "Body")
    context.insert(browserComp)
    let browserLink = PublishedLink("https://medium.com/@alexwrites/browser-story-abcdef123456", platform: .medium)!
    // Attempting to attach an account directly to a browser-linked Medium story must fail
    var rejectedUnverifiedAccount = false
    do {
      _ = try service.attachLivePostURL(browserLink, for: browserComp, account: account, workflowName: "Browser", workflowVersionNumber: 1, publishedAt: t0)
    } catch PublishedLinkError.invalidAccount {
      rejectedUnverifiedAccount = true
    }
    precondition(rejectedUnverifiedAccount)
    let browserPost = try service.attachLivePostURL(browserLink, for: browserComp, account: nil, workflowName: "Browser", workflowVersionNumber: 1, publishedAt: t0)
    precondition(!browserPost.supportsAutomaticCollection)
    precondition(browserPost.supportsManualMetrics)
    precondition(browserPost.trackingStatus(account: account) == .manualOnly)
    // Manual entry works without account or automatic tracking (even without views!)
    try service.recordMetrics([.claps: 7], for: browserPost, capturedAt: t1)
    precondition(browserPost.resolvedMediumStats().value(for: .claps) == 7)
    precondition(browserPost.manualCounts.count == 1)
    // Restoring a server-verified public receipt enables automatic collection capability
    try service.restoreMediumReceipt(
      publicationKey: UUID().uuidString, account: account, remoteID: "abcdef123456", publishStatus: "public", for: browserPost
    )
    precondition(browserPost.supportsAutomaticCollection)

    // 10. 503 and 422 RapidAPI errors never flip analyticsState to .reconnectRequired or remoteStatus to .deletedRemotely
    for (statusCode, message) in [(503, "Medium analytics provider is temporarily unavailable."), (422, "Public Medium stats aren't available yet.")] {
      let failingRegistry = PublishingConnectorRegistry(connectors: [.medium: FailingMediumConnector(status: statusCode, message: message)])
      let failingPerf = PerformanceTrackingService(context: context, registry: failingRegistry)
      publishedPost.analyticsState = .active
      publishedPost.remoteStatus = .live
      _ = await failingPerf.refresh(post: publishedPost, account: account, manual: true)
      precondition(publishedPost.analyticsState != .reconnectRequired, "RapidAPI \(statusCode) must never mark account reconnectRequired")
      precondition(publishedPost.remoteStatus != .deletedRemotely, "RapidAPI \(statusCode) must never mark story deletedRemotely")
      if case .delayed = publishedPost.trackingStatus(account: account) {
        // Expected non-destructive delayed status
      } else {
        preconditionFailure("Expected delayed tracking status after RapidAPI \(statusCode)")
      }
      // Manual stats remain editable even during provider outages
      try service.recordMetrics([.views: 210, .reads: 105], for: publishedPost, capturedAt: t3.addingTimeInterval(600))
      precondition(publishedPost.resolvedMediumStats().value(for: .views) == 210)
    }

    print("PASS: Medium connector, URL parsing, hybrid manual+medium2 resolution, replay, reports, and outage isolation")
  }
}
