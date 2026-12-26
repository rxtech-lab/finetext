import Foundation
import SwiftData

/// Fixtures for disposable demo workspaces and tests.
enum StarterFlows {
  static let launchSummary = "Summarize the update in a conversational tone."

  @MainActor static func populateDemo(in context: ModelContext) {
    seedIfNeeded(in: context)
    PerformanceTrackingService.seedDemoDataIfNeeded(in: context)
    let accounts = (try? context.fetch(FetchDescriptor<PublishingAccount>())) ?? []
    let workflows = (try? context.fetch(FetchDescriptor<Workflow>())) ?? []
    let starter = workflows.first { $0.name == "Multilingual Launch" }
    let initial = ContentDraft(
      title: "Product announcement",
      originalText: """
      ## FineText Flows are here

      Today we're introducing a new way to **create and publish content** across platforms with *reusable* FineText flows.

      - Write once with rich formatting and inline Markdown shortcuts
      - Automatically adapt to plain text or Markdown per platform
      - Review every post before publishing at [finetext.app](https://finetext.app)

      > One draft, tailored for every channel.
      """,
      workflowID: starter?.id,
      enabledPlatforms: starter?.targetPlatforms ?? [.x, .linkedin, .youtube]
    )
    initial.selectedWorkflowVersionNumber = starter?.currentVersionNumber
    context.insert(initial)
    let launch = FetchDescriptor<PublishedPost>(predicate: #Predicate {
      $0.remotePostID == "demo_x_1" || $0.remotePostID == "demo_yt_1" || $0.remotePostID == "demo_li_1" || $0.remotePostID == "demo_medium_a1b2c3d4e5f6"
    })
    for post in (try? context.fetch(launch)) ?? [] { post.draftID = initial.id }
    PostReportWriter.seedDemo(in: context)
    // Seed an initial realistic multi-platform Composer batch (X ready, YouTube needs video, TikTok export-only)
    let xComp = PlatformComposition(
      draftID: initial.id,
      platform: .x,
      caption: "Today we're launching FineText flows — turn one draft into localized posts across X, LinkedIn, and YouTube without repeating work.",
      languageCode: "en",
      translationTimingRaw: TranslationTiming.translateFirst.rawValue
    )
    xComp.accountID = accounts.first(where: { $0.platform == .x && $0.handle == "@finetext" })?.id
    xComp.selectedForPublish = true
    let ytComp = PlatformComposition(
      draftID: initial.id,
      platform: .youtube,
      title: "FineText Flows — Multilingual Product Launch",
      caption: "Watch how FineText turns one product announcement into localized posts, narration, and platform-ready videos.",
      languageCode: "ja",
      translationTimingRaw: TranslationTiming.translateFirst.rawValue
    )
    ytComp.accountID = accounts.first(where: { $0.platform == .youtube })?.id
    ytComp.selectedForPublish = false
    let ttComp = PlatformComposition(
      draftID: initial.id,
      platform: .tiktok,
      caption: "One draft, three localized channels with FineText reusable flows. #FineText #MacApps",
      languageCode: "en",
      translationTimingRaw: TranslationTiming.none.rawValue
    )
    ttComp.accountID = accounts.first(where: { $0.platform == .tiktok })?.id
    ttComp.selectedForPublish = false
    context.insert(xComp)
    context.insert(ytComp)
    context.insert(ttComp)
    #if DEBUG
    if CommandLine.arguments.contains("-FineTextBlogPreview") {
      let account = PublishingAccount(platform: .flowcyBlog, handle: "editor@example.com", displayName: "Flowcy Blog",
                                      accountKind: "RxLab admin", remoteAccountID: "demo", isSimulated: true)
      context.insert(account)
      let blog = PlatformComposition(draftID: initial.id, platform: .flowcyBlog, caption: "")
      blog.accountID = account.id
      blog.selectedForPublish = false
      try? blog.applyBlog(BlogDocument(slug: "inside-flowcy", translations: [
        BlogTranslation(locale: "en", title: "Inside the Flowcy workspace", markdown: "## From an issue to a release\n\nStart with a task and follow its pull request through review."),
        BlogTranslation(locale: "zh-HK", title: "走進 Flowcy 工作區", markdown: "## 從議題到發佈\n\n從任務開始，跟進拉取請求的審核進度。")
      ]))
      context.insert(blog)
      let receipt = PublishedPost(draftID: initial.id, platform: .flowcyBlog, accountID: account.id,
        accountHandle: account.handle, workflowName: "Multilingual Launch", title: blog.title, caption: blog.caption,
        publishedURL: blog.blogDocument.url.absoluteString, remotePostID: "demo_blog")
      context.insert(receipt)
      receipt.snapshots.append(MetricSnapshot(postID: receipt.id, metrics: [.reads: 1240, .likes: 82, .averageStaySeconds: 96, .finishPercent: 74]))
      receipt.lastRefreshSucceededAt = .now
      receipt.nextRefreshAt = .now.addingTimeInterval(3600)
    }
    #endif
    try? context.save()
  }

  @MainActor static func seedIfNeeded(in context: ModelContext) {
    let existing = (try? context.fetch(FetchDescriptor<Workflow>())) ?? []
    guard existing.isEmpty else { return }

    let defs: [(name: String, summary: String, version: Int, usage: Int, steps: [WorkflowStepDefinition])] = [
      (
        name: "Multilingual Launch",
        summary: "Research, fact check, translate into Japanese, and adapt for X, LinkedIn, and YouTube.",
        version: 2,
        usage: 12,
        steps: multilingualLaunchSteps()
      ),
      (
        name: "Quick Social Post",
        summary: "Rewrite and humanize an announcement for X and Threads.",
        version: 4,
        usage: 28,
        steps: quickSocialPostSteps()
      ),
      (
        name: "Visual Announcement",
        summary: "Generate an accompanying image and prepare captions for Instagram and Facebook.",
        version: 1,
        usage: 7,
        steps: visualAnnouncementSteps()
      ),
      (
        name: "Short Video",
        summary: "Write a narrative script, generate video, narration, and music, then compose for YouTube and TikTok.",
        version: 3,
        usage: 9,
        steps: shortVideoSteps()
      ),
      (
        name: "Research Article",
        summary: "Find references, check claims, and prepare long-form LinkedIn and short-form X versions.",
        version: 1,
        usage: 5,
        steps: researchArticleSteps()
      ),
    ]

    for def in defs {
      let workflow = Workflow(name: def.name, summary: def.summary, isStarter: true)
      workflow.currentVersionNumber = def.version
      workflow.usageCount = def.usage
      workflow.lastUsedAt = Calendar.current.date(byAdding: .day, value: -1, to: .now)
      context.insert(workflow)

      if def.version > 1 {
        let v1 = WorkflowVersion(
          workflowID: workflow.id,
          versionNumber: 1,
          changeNote: "Initial starter flow",
          steps: def.steps
        )
        v1.createdAt = Calendar.current.date(byAdding: .day, value: -14, to: .now) ?? .now
        workflow.versions.append(v1)
      }

      let current = WorkflowVersion(
        workflowID: workflow.id,
        versionNumber: def.version,
        changeNote: def.version > 1 ? "Refined platform instructions" : "Initial starter flow",
        steps: def.steps
      )
      workflow.versions.append(current)
    }

    try? context.save()
  }

  static func multilingualLaunchSteps() -> [WorkflowStepDefinition] {
    WorkflowGraphBuilder.addingComposePosts(to: [
      WorkflowStepDefinition(kind: .originalText, title: "Original text", orderIndex: 0),
      WorkflowStepDefinition(
        kind: .findReferences,
        title: "Find references",
        orderIndex: 1,
        instructions: "Find authoritative sources and product documentation supporting key claims."
      ),
      WorkflowStepDefinition(
        kind: .factCheck,
        title: "Fact check",
        orderIndex: 2,
        instructions: "Verify statistics, dates, and product claims against retrieved sources."
      ),
      WorkflowStepDefinition(
        kind: .translate,
        title: "Translate → Japanese",
        orderIndex: 3,
        instructions: "Translate accurately with consistent product terminology.",
        targetLanguageCode: "ja"
      ),
      WorkflowStepDefinition(
        kind: .splitByPlatform,
        title: "Split by platform",
        orderIndex: 4,
        splitPlatforms: [.x, .linkedin, .youtube]
      ),
      WorkflowStepDefinition(
        kind: .rewrite,
        title: "Rewrite",
        branchPlatform: .x,
        orderIndex: 0,
        instructions: launchSummary,
        toneRaw: Tone.casual.rawValue,
        presetID: "x"
      ),
      WorkflowStepDefinition(
        kind: .generateImage,
        title: "Generate Hero Image",
        branchPlatform: .x,
        orderIndex: 1,
        instructions: "Clean editorial product announcement illustration in daylight.",
        aspectRatio: "16:9"
      ),
      WorkflowStepDefinition(
        kind: .rewrite,
        title: "Rewrite",
        branchPlatform: .linkedin,
        orderIndex: 0,
        instructions: "Write a credible, structured product launch post for professionals.",
        toneRaw: Tone.professional.rawValue,
        presetID: "linkedin"
      ),
      WorkflowStepDefinition(
        kind: .generateNarrative,
        title: "Japanese Script",
        branchPlatform: .youtube,
        orderIndex: 0,
        instructions: "Write a 30-second spoken product intro script matching the Japanese translation."
      ),
      WorkflowStepDefinition(
        kind: .generateVideo,
        title: "Generate video",
        branchPlatform: .youtube,
        orderIndex: 1,
        instructions: "Smooth macOS studio product walkthrough clip.",
        durationSeconds: VideoLength.short.seconds,
        aspectRatio: "16:9",
        filmStudioMode: .combined
      ),
      WorkflowStepDefinition(
        kind: .generateNarration,
        title: "Generate narration",
        branchPlatform: .youtube,
        orderIndex: 2,
        instructions: "Warm, natural voiceover narration."
      ),
      WorkflowStepDefinition(
        kind: .compose,
        title: "Render final video",
        branchPlatform: .youtube,
        orderIndex: 3,
        instructions: "Combine video clip and narration into a 16:9 YouTube export."
      ),
    ])
  }

  static func quickSocialPostSteps() -> [WorkflowStepDefinition] {
    WorkflowGraphBuilder.addingComposePosts(to: [
      WorkflowStepDefinition(kind: .originalText, title: "Original text", orderIndex: 0),
      WorkflowStepDefinition(
        kind: .splitByPlatform,
        title: "Split by platform",
        orderIndex: 1,
        splitPlatforms: [.x, .threads]
      ),
      WorkflowStepDefinition(
        kind: .rewrite,
        title: "Rewrite",
        branchPlatform: .x,
        orderIndex: 0,
        instructions: "Crisp hook and clear takeaway for X.",
        toneRaw: Tone.concise.rawValue,
        presetID: "x"
      ),
      WorkflowStepDefinition(
        kind: .humanize,
        title: "Humanize",
        branchPlatform: .x,
        orderIndex: 1,
        instructions: "Remove robotic phrasing while preserving facts."
      ),
      WorkflowStepDefinition(
        kind: .rewrite,
        title: "Rewrite",
        branchPlatform: .threads,
        orderIndex: 0,
        instructions: "Conversational update inviting replies.",
        toneRaw: Tone.friendly.rawValue,
        presetID: "threads"
      ),
      WorkflowStepDefinition(
        kind: .humanize,
        title: "Humanize",
        branchPlatform: .threads,
        orderIndex: 1,
        instructions: "Keep wording relaxed and authentic."
      ),
    ])
  }

  static func visualAnnouncementSteps() -> [WorkflowStepDefinition] {
    WorkflowGraphBuilder.addingComposePosts(to: [
      WorkflowStepDefinition(kind: .originalText, title: "Original text", orderIndex: 0),
      WorkflowStepDefinition(
        kind: .generateImage,
        title: "Generate visual",
        orderIndex: 1,
        instructions: "Editorial product visual with soft studio daylight and clean layout.",
        aspectRatio: "4:5"
      ),
      WorkflowStepDefinition(
        kind: .splitByPlatform,
        title: "Split by platform",
        orderIndex: 2,
        splitPlatforms: [.instagram, .facebook]
      ),
      WorkflowStepDefinition(
        kind: .rewrite,
        title: "Instagram Caption",
        branchPlatform: .instagram,
        orderIndex: 0,
        instructions: "Engaging caption with concise hashtags.",
        toneRaw: Tone.friendly.rawValue,
        presetID: "instagram"
      ),
      WorkflowStepDefinition(
        kind: .rewrite,
        title: "Facebook Post",
        branchPlatform: .facebook,
        orderIndex: 0,
        instructions: "Clear introduction with context and call to action.",
        toneRaw: Tone.informative.rawValue,
        presetID: "facebook"
      ),
    ])
  }

  static func shortVideoSteps() -> [WorkflowStepDefinition] {
    WorkflowGraphBuilder.addingComposePosts(to: [
      WorkflowStepDefinition(kind: .originalText, title: "Original text", orderIndex: 0),
      WorkflowStepDefinition(
        kind: .generateNarrative,
        title: "Write video script",
        orderIndex: 1,
        instructions: "Hook in the first 3 seconds, then 2 concise proof points."
      ),
      WorkflowStepDefinition(
        kind: .generateVideo,
        title: "Generate video",
        orderIndex: 2,
        instructions: "Dynamic product highlight motion clip.",
        durationSeconds: VideoLength.short.seconds,
        aspectRatio: "9:16",
        filmStudioMode: .combined
      ),
      WorkflowStepDefinition(
        kind: .generateNarration,
        title: "Generate narration",
        orderIndex: 3,
        instructions: "Clear, upbeat narrator pacing."
      ),
      WorkflowStepDefinition(
        kind: .generateMusic,
        title: "Generate music",
        orderIndex: 4,
        instructions: "Subtle modern ambient bed at 20% volume."
      ),
      WorkflowStepDefinition(
        kind: .splitByPlatform,
        title: "Split by platform",
        orderIndex: 5,
        splitPlatforms: [.youtube, .tiktok]
      ),
      WorkflowStepDefinition(
        kind: .compose,
        title: "Compose YouTube Short",
        branchPlatform: .youtube,
        orderIndex: 0,
        instructions: "Prepare title, description, and rendered vertical video."
      ),
      WorkflowStepDefinition(
        kind: .compose,
        title: "Compose TikTok",
        branchPlatform: .tiktok,
        orderIndex: 0,
        instructions: "Prepare vertical video export and concise caption."
      ),
    ])
  }

  static func researchArticleSteps() -> [WorkflowStepDefinition] {
    WorkflowGraphBuilder.addingComposePosts(to: [
      WorkflowStepDefinition(kind: .originalText, title: "Original text", orderIndex: 0),
      WorkflowStepDefinition(
        kind: .findReferences,
        title: "Find references",
        orderIndex: 1,
        instructions: "Gather primary sources and benchmark data."
      ),
      WorkflowStepDefinition(
        kind: .factCheck,
        title: "Fact check",
        orderIndex: 2,
        instructions: "Flag unsupported claims and conflicting dates.",
        requiresReview: true
      ),
      WorkflowStepDefinition(
        kind: .splitByPlatform,
        title: "Split by platform",
        orderIndex: 3,
        splitPlatforms: [.linkedin, .x]
      ),
      WorkflowStepDefinition(
        kind: .rewrite,
        title: "Long-form LinkedIn",
        branchPlatform: .linkedin,
        orderIndex: 0,
        instructions: "Structured insight post citing verified findings.",
        toneRaw: Tone.informative.rawValue,
        presetID: "linkedin"
      ),
      WorkflowStepDefinition(
        kind: .rewrite,
        title: "Short-form X",
        branchPlatform: .x,
        orderIndex: 0,
        instructions: "Lead with the sharpest verified takeaway.",
        toneRaw: Tone.bold.rawValue,
        presetID: "x"
      ),
    ])
  }
}
