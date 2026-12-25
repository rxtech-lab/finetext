import Foundation

/// Plain step descriptions, and the checks that keep unfaithful model answers off screen.
enum FlowExplainerTests {
  static func step(_ kind: StepKind, _ name: String? = nil, _ platform: PublishingPlatform, language: String? = nil) -> WorkflowStepDefinition {
    var step = WorkflowStepDefinition(kind: kind, branchPlatform: platform, targetLanguageCode: language)
    if let name { step.setStepAlias(name) }
    return step
  }

  static var film: [WorkflowStepDefinition] {
    var title = step(.rewrite, "英文标题", .youtube)
    title.isPostPart = true
    return [step(.generateVideo, "中文原片 · 普通话", .youtube), step(.translateVideo, nil, .youtube, language: "en"),
            title, step(.rewrite, "英文 · @bardplusstudio", .youtube)]
  }

  @MainActor static func run() async {
    let starter = StarterFlows.multilingualLaunchSteps()
    let post = FlowExplainer.Plan(platform: .linkedin, steps: starter, language: "en").fallback
    precondition(post == "Rewrites the draft as a post in Japanese and adds a post to Composer.", post)
    let launch = starter.filter { $0.kind != .composePost }
    func summary(_ platform: PublishingPlatform, _ language: String = "en") -> FlowExplainer.Plan {
      FlowExplainer.Plan(platform: platform, steps: launch, language: language)
    }
    let x = summary(.x)
    precondition(x.fallback == "Rewrites the draft as a post in Japanese and creates an image.", x.fallback)
    precondition(summary(.linkedin).fallback == "Rewrites the draft as a post in Japanese.")
    let video = summary(.youtube)
    precondition(video.fallback == "Writes a script in Japanese and renders a narrated video.", video.fallback)
    precondition(!video.needsCondensing)
    precondition(x.accepts("Drafts a post in Japanese with an image."))
    precondition(!x.accepts("Drafts a post with an image."), "Missing shared language")
    precondition(!x.accepts("We draft a post in Japanese with an image."))
    precondition(!x.accepts("First WE write a post in Japanese. Then we draw a picture."))
    precondition(!x.accepts("Our post in Japanese includes an image."))
    precondition(x.accepts("Drafts a weekly update in Japanese with an image."), "Match whole words only")

    let chinese = summary(.linkedin, "zh-CN")
    let traditional = summary(.linkedin, "zh-TW")
    precondition(chinese.fallback == "用日语改写帖子。" && chinese.accepts(chinese.fallback), chinese.fallback)
    precondition(traditional.fallback == "用日文改寫貼文。" && traditional.accepts(traditional.fallback), traditional.fallback)
    precondition(!chinese.accepts("我们用日语改写帖子。") && !traditional.accepts("我們用日文改寫貼文。"))
    precondition(!chinese.accepts("Drafts a post in Japanese.") && !chinese.accepts("撰写帖子。"))
    precondition(chinese != traditional && chinese != summary(.linkedin))

    let override = step(.rewrite, "Company", .linkedin, language: "fr")
    let french = FlowExplainer.Plan(platform: .linkedin, steps: launch.filter { $0.branchPlatform != .linkedin } + [override], language: "en")
    precondition(french.targets == ["French"] && french.fallback == "Rewrites the draft as a post in French.")
    precondition(!french.accepts("Drafts a post in Japanese."))
    let original = FlowExplainer.Plan(platform: .linkedin, steps: [step(.rewrite, nil, .linkedin)], language: "en")
    precondition(original.fallback == "Rewrites the draft as a post in the original language.")
    precondition(original != summary(.linkedin), "Changing shared translation invalidates the summary")

    let split = WorkflowStepDefinition(kind: .splitByPlatform, splitPlatforms: [.linkedin])
    let temporary = WorkflowExecutionEngine.effectiveSteps(from: [split], enabledPlatforms: [.x],
      temporaryBranches: [TemporaryBranchOverride(platform: .x, languageCode: "ko")])
    let tempPlan = FlowExplainer.Plan(platform: .x, steps: temporary, language: "en")
    precondition(tempPlan.fallback == "Rewrites the draft as a post in Korean and adds a post to Composer.", tempPlan.fallback)

    let plan = FlowExplainer.Plan(platform: .youtube, steps: film, language: "en")
    precondition(plan.steps == ["creates a video (中文原片 · 普通话)", "translates the video into English",
                                "drafts part of the post in English (英文标题)", "rewrites the draft as a post in English (英文 · @bardplusstudio)"], "\(plan.steps)")
    precondition(plan.accounts == ["@bardplusstudio"] && plan.prompt.contains("YouTube"))
    precondition(plan == FlowExplainer.Plan(platform: .youtube, steps: film, language: "en"), "Equal steps share an explanation")
    precondition(FlowExplainer.accounts(in: "给 @siriy1的帖子, @a.b.") == ["@siriy1", "@a.b"])
    precondition(plan.accepts("Creates a video in English and drafts a post for @bardplusstudio."))
    precondition(!plan.accepts("Creates a video and drafts a post for @bardplusstudio."), "Missing language")
    precondition(!plan.accepts("Creates a video in English and drafts a post."), "Missing account")
    precondition(!plan.accepts("Creates a video in English for @bardplusstudio and a post for @hanako."), "Invented account")
    precondition(!plan.accepts("Ein Video mit dem Titel English und einen Beitrag für @bardplusstudio erstellen."), "Wrong language")
    precondition(!plan.accepts("") && !plan.accepts(plan.prompt), "Repeats the prompt")
    precondition(!plan.accepts("Creates an English video with 英文标题 for @bardplusstudio."), "Copied a name")

    var account = step(.rewrite, "Title", .instagram, language: "zh-Hans")
    account.destinationAlias = "@we"
    var other = step(.rewrite, nil, .instagram, language: "en")
    other.destinationAlias = "@marie"
    let paired = FlowExplainer.Plan(platform: .instagram, steps: [account, other], language: "en")
    precondition(paired.targets == ["Simplified Chinese", "English"] && paired.accounts == ["@we", "@marie"])
    precondition(paired.accepts("Drafts a post in Simplified Chinese for @we and one in English for @marie."))
    precondition(!paired.accepts("Drafts posts in Simplified Chinese for @we and @marie."))

    precondition(!FlowExplainer.canExplain(paired), "Keep distinct language/account pairs together")
    precondition(paired.fallback.contains("post in Simplified Chinese (@we)") && paired.fallback.contains("post in English (@marie)"), paired.fallback)
    other.targetLanguageCode = nil
    let independent = FlowExplainer.Plan(platform: .instagram, steps: launch + [account, other], language: "en")
    precondition(independent.fallback.contains("post in Japanese (@marie)"), independent.fallback)
    let traditionalPost = FlowExplainer.Plan(platform: .x, steps: [step(.rewrite, nil, .x, language: "zh-Hant")], language: "en")
    precondition(traditionalPost.fallback == "Rewrites the draft as a post in Traditional Chinese.")
    precondition(!traditionalPost.accepts("Rewrites the draft as a post in Simplified Chinese."))
    let englishPost = FlowExplainer.Plan(platform: .x, steps: [step(.rewrite, nil, .x, language: "en")], language: "en")
    precondition(englishPost.fallback == "Rewrites the draft as a post in English." && englishPost != traditionalPost)
    precondition(!englishPost.accepts("We write a post in English."))
    let threads = FlowExplainer.Plan(platform: .threads, steps: [step(.rewrite, "Threads 帖子", .threads)], language: "en")
    precondition(threads.accounts.isEmpty && !threads.instructions.contains("@"), "Example accounts must not leak into the answer")
    var email = step(.sendEmail, nil, .gmail)
    email.emailTo = "friend@example.com"
    precondition(FlowExplainer.Plan(platform: .gmail, steps: [email], language: "en").steps == ["sends the email"], "Recipients stay out of the prompt")
    let empty = await FlowExplainer.explain(FlowExplainer.Plan(platform: .x, steps: []))
    precondition(empty == nil)
    print("PASS: neutral platform summaries preserve shared and explicit languages, handles and localized fallbacks")
  }
}
