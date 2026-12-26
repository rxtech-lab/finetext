import XCTest

@MainActor
final class MobileWorkspaceTests: XCTestCase {
  private var app: XCUIApplication!
  private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

  private func launch(_ arguments: [String] = []) throws {
    continueAfterFailure = false
    let identifier = ProcessInfo.processInfo.environment["FINETEXT_TEST_APP_ID"] ?? ""
    try XCTSkipUnless(identifier.hasPrefix("app.rxlab.finetext.verification"),
                      "Set MOBILE_BUNDLE_SUFFIX=.verification to run against a separate app.")
    if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
    app = XCUIApplication(bundleIdentifier: identifier)
    app.launchArguments = ["-FineTextDemo"] + arguments
    app.launch()
    // Insights opens first. On iPhone the sidebar is one step back.
    XCTAssertTrue(element("insights.period").waitForExistence(timeout: 20))
    if !isPad { app.navigationBars.buttons.firstMatch.tap() }
    XCTAssertTrue(app.staticTexts["Demo session"].waitForExistence(timeout: 5))
  }

  private func capture(_ title: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = title
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func element(_ identifier: String) -> XCUIElement { app.descendants(matching: .any)[identifier].firstMatch }

  private func open(_ section: String) {
    if !app.staticTexts["Demo session"].isHittable { app.navigationBars.buttons.firstMatch.tap() }
    element("section." + section).tap()
  }

  /// iPad shows the first draft right away. iPhone pushes it from the list.
  private func openDraft() -> XCUIElement {
    open("drafts")
    if !isPad {
      XCTAssertTrue(element("draft.Product announcement").waitForExistence(timeout: 5))
      capture("Drafts")
      element("draft.Product announcement").tap()
    }
    let editor = app.textViews["draftEditor"]
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    return editor
  }

  func testBlogComposer() throws {
    try launch(["-AppleLanguages", "(en)", "-FineTextBlogPreview"])
    XCTAssertFalse(element("section.blog").exists)
    open("accounts")
    XCTAssertTrue(element("account.flowcyBlog").waitForExistence(timeout: 5))
    if !element("account.flowcyBlog").isHittable { app.swipeUp() }
    capture("Blog account")
    open("published")
    let receipt = element("published.post.demo_blog")
    XCTAssertTrue(receipt.waitForExistence(timeout: 5))
    receipt.tap()
    XCTAssertTrue(app.staticTexts["Reads"].firstMatch.waitForExistence(timeout: 5))
    capture("Blog metrics")
    if !isPad { app.navigationBars.buttons.firstMatch.tap() }
    open("composer")
    let post = element("post.flowcyBlog")
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    post.tap()
    let options = element("blog.options")
    XCTAssertTrue(options.waitForExistence(timeout: 5))
    capture("Blog composition")
    options.tap()
    XCTAssertTrue(app.navigationBars["Compose Blog Post"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.textFields["Title"].exists)
    capture("Blog editor")
    app.buttons["Media"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Post Media"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Cover Image"].exists)
    XCTAssertTrue(app.staticTexts["Video"].exists)
    capture("Blog media")
  }

  func testServerAccountConnection() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("accounts")
    let connect = app.buttons["Connect Account"]
    XCTAssertTrue(connect.waitForExistence(timeout: 5))
    connect.tap()
    XCTAssertTrue(app.navigationBars["Connect Account"].waitForExistence(timeout: 5))
    let picker = element("accounts.provider")
    picker.tap()
    XCTAssertTrue(app.buttons["YouTube"].waitForExistence(timeout: 5))
    app.buttons["X"].tap()
    XCTAssertTrue(app.switches["Request analytics access"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.textFields["X client ID"].exists)
    XCTAssertFalse(app.buttons["API Setup"].exists)
    capture("Connect X")
    app.buttons["Cancel"].tap()
  }

  func testPublishingPoints() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("insights")
    let button = element("posts.topUp")
    XCTAssertTrue(button.waitForExistence(timeout: 5))
    button.tap()
    XCTAssertTrue(app.staticTexts["Demo balance"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Analytics refresh"].exists)
    XCTAssertTrue(app.staticTexts["Video post"].exists)
    capture("Publishing points")
    app.buttons["Done"].tap()
    open("published")
    XCTAssertTrue(element("posts.topUp").waitForExistence(timeout: 5))
  }

  func testInsightsDashboard() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("insights")
    let audience = element("insights.widget.audience"), interactions = element("insights.widget.interactions")
    XCTAssertTrue(audience.waitForExistence(timeout: 5))
    capture("Insights dashboard")

    element("insights.options").tap()
    app.buttons["Customize Dashboard"].tap()
    let handle = element("insights.move.audience")
    XCTAssertTrue(handle.waitForExistence(timeout: 5))
    XCTAssertLessThan(audience.frame.minX, interactions.frame.minX)
    let center = CGVector(dx: 0.5, dy: 0.5)
    handle.coordinate(withNormalizedOffset: center).press(forDuration: 0.1,
      thenDragTo: element("insights.move.interactions").coordinate(withNormalizedOffset: center), withVelocity: .slow, thenHoldForDuration: 0.3)
    expect { audience.frame.minX > interactions.frame.minX }
    capture("Moved component")

    let size = audience.frame.size
    let corner = element("insights.resize.audience").coordinate(withNormalizedOffset: center)
    corner.press(forDuration: 0.1, thenDragTo: corner.withOffset(CGVector(dx: 0, dy: 150)), withVelocity: .slow, thenHoldForDuration: 0.3)
    expect { audience.frame.height > size.height + 100 }
    capture("Resized component")
    app.buttons["Undo"].firstMatch.tap()
    expect { abs(audience.frame.height - size.height) < 2 }
    element("insights.remove.audience").tap()
    XCTAssertTrue(audience.waitForNonExistence(timeout: 5))
    element("insights.done").tap()

    element("insights.add").tap()
    let preset = element("insights.add.audience")
    for _ in 0..<4 where !(preset.exists && preset.isHittable) { app.swipeUp() }
    capture("Add Component")
    preset.tap()
    app.buttons["Done"].firstMatch.tap()
    XCTAssertTrue(audience.waitForExistence(timeout: 5))

    element("insights.options").tap()
    app.buttons["Choose a Layout…"].tap()
    XCTAssertTrue(element("insights.layout.engagement").waitForExistence(timeout: 5))
    capture("Layouts")
    element("insights.layout.engagement").tap()
    app.buttons["Replace Dashboard"].tap()
    XCTAssertTrue(element("insights.widget.reply-rate").waitForExistence(timeout: 5))
    capture("Engagement layout")
  }

  private func expect(_ condition: @escaping () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
    let met = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [met], timeout: 5), .completed, file: file, line: line)
  }

  func testPublishedLink() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("published")
    element("published.addLink").tap()
    let draft = element("published.draft.Product announcement")
    XCTAssertTrue(draft.waitForExistence(timeout: 5))
    let url = app.textFields["published.url"]
    XCTAssertFalse(url.exists)
    capture("Choose Draft")
    draft.tap()
    let post = element("published.choice.X")
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    XCTAssertTrue(element("published.choice.YouTube").exists)
    XCTAssertFalse(url.exists)
    capture("Choose Post")
    post.tap()
    XCTAssertTrue(url.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Save"].isEnabled)
    capture("Selected Composer post")
    url.tap()
    url.typeText("https://x.com/demo/status/123456789")
    XCTAssertTrue(app.buttons["Save"].isEnabled)
    capture("Add Published Link")
    app.buttons["Save"].tap()
    let receipt = element("published.post.123456789")
    XCTAssertTrue(receipt.waitForExistence(timeout: 5))
    receipt.tap()
    app.buttons["Record Impressions"].tap()
    let count = app.textFields["published.count"]
    count.tap()
    count.typeText("1234")
    app.buttons["Save"].tap()
    XCTAssertTrue(app.buttons["Record Impressions"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Count saved"].waitForNonExistence(timeout: 5))
    let total = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1,234' OR value CONTAINS '1,234'"))
    XCTAssertTrue(total.firstMatch.waitForExistence(timeout: 5))
    capture("Browser post tracking")
    if !isPad { app.navigationBars.buttons.firstMatch.tap() }
    open("composer")
    element("post.x").tap()
    XCTAssertTrue(element("composer.published").waitForExistence(timeout: 5))
  }

  func testComposerBrowserLink() throws {
    try launch(["-AppleLanguages", "(en)", "-FineTextMockBrowser"])
    open("composer")
    element("post.x").tap()
    let share = element("composer.browser")
    let published = element("composer.published")
    let url = app.textFields["published.url"]
    XCTAssertTrue(share.waitForExistence(timeout: 5))
    XCTAssertFalse(published.exists)
    share.tap()
    XCTAssertTrue(url.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Save"].isEnabled)
    capture("Browser link prompt")
    app.buttons["Cancel"].tap()
    XCTAssertTrue(url.waitForNonExistence(timeout: 5))
    XCTAssertFalse(published.exists)
    share.tap()
    XCTAssertTrue(url.waitForExistence(timeout: 5))
    url.tap()
    url.typeText("https://x.com/demo/status/789456123")
    app.buttons["Save"].tap()
    XCTAssertTrue(published.waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Marked as published"].waitForNonExistence(timeout: 6))
    capture("Published in Composer")
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(element("post.x").waitForExistence(timeout: 5))
    XCTAssertTrue(element("post.x").label.contains("Published"))
    capture("Published Composer list")
  }

  func testCorrectPublishedCount() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("published")
    let post = element("published.post.demo_x_1")
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    post.press(forDuration: 1)
    let record = app.buttons["Record Impressions…"]
    let edit = app.buttons["Edit Impressions…"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    XCTAssertFalse(edit.exists)
    record.tap()
    let count = app.textFields["published.count"]
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    count.tap()
    count.typeText("1234")
    app.buttons["Save"].tap()
    XCTAssertTrue(count.waitForNonExistence(timeout: 5))
    post.press(forDuration: 1)
    XCTAssertTrue(edit.waitForExistence(timeout: 5))
    capture("Published count menu")
    edit.tap()
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    XCTAssertEqual(count.value as? String, "1234")
    XCTAssertFalse(app.buttons["Save"].isEnabled)
    count.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).doubleTap()
    count.typeText("1235")
    capture("Correct impressions")
    app.buttons["Save"].tap()
    XCTAssertTrue(count.waitForNonExistence(timeout: 5))
    post.press(forDuration: 1)
    edit.tap()
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    XCTAssertEqual(count.value as? String, "1235")
    app.buttons["Cancel"].tap()
  }

  func testEditPublishedAccount() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("published")
    let post = element("published.post.demo_x_1")
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    post.press(forDuration: 1)
    app.buttons["Edit…"].tap()
    let picker = element("published.edit.account")
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    picker.tap()
    app.buttons["Personal · @alexwrites"].tap()
    capture("Change analytics account")
    app.buttons["Save"].tap()
    XCTAssertTrue(app.staticTexts["Analytics account updated"].waitForExistence(timeout: 5))
    post.tap()
    XCTAssertTrue(app.staticTexts["@alexwrites"].waitForExistence(timeout: 5))
  }

  func testPostReport() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("published")
    let post = element("published.post.demo_x_1")
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    post.tap()
    let chart = app.staticTexts["Likes, next to your typical post"]
    for _ in 0..<6 where !(chart.exists && chart.isHittable) { app.swipeUp() }
    XCTAssertTrue(chart.exists)
    capture("Post report")
    let improve = app.buttons["published.improve"]
    for _ in 0..<4 where !(improve.exists && improve.isHittable) { app.swipeUp() }
    XCTAssertTrue(app.staticTexts["What to change"].exists)
    capture("Post suggestions")
    improve.tap()
    XCTAssertTrue(app.textViews.containing(NSPredicate(format: "value CONTAINS 'Read the report for my X post'")).firstMatch.waitForExistence(timeout: 5)
      || app.textFields.containing(NSPredicate(format: "value CONTAINS 'Read the report for my X post'")).firstMatch.exists)
    capture("Improve with agent")
  }

  func testDraftReport() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("published")
    element("published.post.demo_x_1").tap()
    let overview = app.buttons["published.draftReport"]
    XCTAssertTrue(overview.waitForExistence(timeout: 5))
    overview.tap()
    XCTAssertTrue(app.staticTexts["What worked"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["What held it back"].exists)
    capture("Draft report")
    let improve = app.buttons["published.improve"]
    for _ in 0..<5 where !(improve.exists && improve.isHittable) { app.swipeUp() }
    improve.tap()
    let prompt = NSPredicate(format: "value CONTAINS 'all posts from my draft' AND value CONTAINS 'Report ID'")
    XCTAssertTrue(app.textViews.containing(prompt).firstMatch.waitForExistence(timeout: 5)
      || app.textFields.containing(prompt).firstMatch.exists)
    capture("Draft report agent prompt")
  }

  func testDraftReportStreaming() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("published")
    element("published.post.demo_x_1").tap()
    app.buttons["published.draftReport"].tap()
    let update = app.buttons["published.writeReport"]
    XCTAssertTrue(update.waitForExistence(timeout: 5))
    update.tap()
    let progress = app.staticTexts["Updating report…"]
    XCTAssertTrue(progress.waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["What worked"].waitForExistence(timeout: 5))
    XCTAssertTrue(progress.exists)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'characters received'")).firstMatch.exists)
    capture("Draft report streaming")
    XCTAssertTrue(update.waitForExistence(timeout: 15))
    XCTAssertFalse(progress.exists)
    XCTAssertTrue(app.staticTexts["What to change"].exists)
  }

  func testRefreshWritesReport() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("published")
    let post = element("published.post.demo_x_8")
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    if post.frame.maxY > app.frame.maxY - 60 { app.swipeUp(velocity: .slow) }
    post.tap()
    let refresh = app.buttons["Refresh Now"]
    XCTAssertTrue(refresh.waitForExistence(timeout: 5))
    refresh.tap()
    app.swipeUp()
    XCTAssertTrue(app.staticTexts["Writing a new report…"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Times seen"].waitForExistence(timeout: 5))
    capture("Report streaming")
    XCTAssertTrue(app.buttons["published.writeReport"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["Likes, next to your typical post"].exists)
    capture("Report written")
  }

  func testTrackingPause() throws {
    try launch(["-AppleLanguages", "(en)"])
    open("published")
    let post = element("published.post.demo_yt_1")
    for _ in 0..<6 where !(post.exists && post.isHittable) { app.swipeUp() }
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    capture("Paused posts")
    post.tap()
    let button = element("published.tracking")
    XCTAssertTrue(button.waitForExistence(timeout: 5))
    XCTAssertEqual(button.label, "Start Tracking")
    XCTAssertTrue(app.staticTexts["Tracking is off"].exists)
    capture("Tracking off")
    button.tap()
    XCTAssertTrue(app.staticTexts["Tracking started"].waitForExistence(timeout: 5))
    XCTAssertEqual(button.label, "Stop Tracking")
    XCTAssertTrue(app.staticTexts["Tracking is on"].exists)
    XCTAssertTrue(element("published.nextRefresh").label.hasPrefix("Next refresh in"))
    capture("Tracking on")
  }

  func testPlatformSummaries() throws {
    try launch(["-AppleLanguages", "(en)"])
    _ = openDraft()
    element("panel.flow").tap()
    XCTAssertTrue(element("flowPicker").waitForExistence(timeout: 5))
    if !isPad {
      // Center the three platform rows without flinging the list into Posts.
      app.staticTexts["Split by platform"].press(forDuration: 0.1, thenDragTo: app.staticTexts["Original text"],
                                                withVelocity: .slow, thenHoldForDuration: 0.3)
    }
    for platform in ["X", "LinkedIn", "YouTube"] {
      let row = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", platform)).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 5))
      XCTAssertTrue(row.label.contains("Japanese"), row.label)
      XCTAssertNil(row.label.range(of: #"(?i)\bwe\b"#, options: .regularExpression), row.label)
      if platform == "YouTube" {
        XCTAssertTrue(row.label.contains("narrated video"), row.label)
        XCTAssertFalse(row.label.contains("Rewrites"), row.label)
      }
    }
    capture("Platform summaries")
  }

  func testFlow() throws {
    try launch()
    open("flows")
    XCTAssertTrue(app.buttons["New Flow"].waitForExistence(timeout: 5))
    app.buttons["New Flow"].tap()
    app.textFields["Flow name"].tap()
    app.textFields["Flow name"].typeText("Offline posts")
    app.buttons["Save"].tap()
    XCTAssertTrue(app.buttons["New Flow"].waitForExistence(timeout: 5))
    _ = openDraft()
    element("panel.flow").tap()
    XCTAssertTrue(element("flowPicker").waitForExistence(timeout: 5))
    element("flowPicker").tap()
    app.buttons["Offline posts"].tap()
    capture("Flow panel")
    app.buttons["Run Flow"].tap()
    XCTAssertTrue(element("run.completed").waitForExistence(timeout: 10))
    let post = element("post.linkedin")
    // Lists create offscreen rows only when scrolled into view.
    for _ in 0..<4 where !(post.exists && post.isHittable) { element("flowPicker").swipeUp() }
    XCTAssertTrue(post.waitForExistence(timeout: 5))
    post.tap()
    XCTAssertTrue(app.buttons["Share Post"].waitForExistence(timeout: 5))
  }

  func testEditor() throws {
    try launch()
    let editor = openDraft()
    capture("Editor")
    let title = element("draftTitle")
    title.tap()
    title.typeText(" updated")
    app.buttons["New Draft"].firstMatch.exists ? app.buttons["New Draft"].firstMatch.tap() : newDraftFromList()
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    editor.tap()
    editor.typeText("# Plans\nWrite **once** today\n- First\nSecond\n\nDone")
    XCTAssertEqual(editor.value as? String, "Plans\nWrite once today\nFirst\nSecond\nDone")
    app.buttons["Bold"].tap()
    XCTAssertTrue(app.buttons["Bold"].isSelected)
    editor.typeText(" now")
    capture("Formatting")
    app.buttons["Ask"].tap()
    XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
    capture("Ask")
    app.staticTexts["Make Shorter"].tap()
    XCTAssertTrue(app.staticTexts["1 queued edit"].waitForExistence(timeout: 5))
    capture("Queued edit")
  }

  private func newDraftFromList() {
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(app.buttons["New Draft"].waitForExistence(timeout: 5))
    app.buttons["New Draft"].tap()
  }

  func testAssistant() throws {
    try launch(["-FineTextAgentPreview"])
    let editor = openDraft()
    element("panel.assistant").tap()
    XCTAssertTrue(app.buttons["Undo"].firstMatch.waitForExistence(timeout: 5) || app.staticTexts["2 queued edits"].exists)
    capture("Assistant")
    element("tool-view-ask_user").tap()
    XCTAssertTrue(app.staticTexts["Your answer"].waitForExistence(timeout: 5))
    capture("Answered question")
    app.buttons["Done"].tap()
    app.buttons["Flowcy Account"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Flowcy"].waitForExistence(timeout: 5))
    capture("Flowcy account")
    app.buttons["Done"].tap()
    app.buttons["Close"].firstMatch.tap()
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
  }

  func testReferencePreview() throws {
    try launch()
    _ = openDraft()
    openTool("References")
    app.buttons["Add Reference"].firstMatch.tap()
    let title = app.textFields["reference.title"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    title.tap()
    title.typeText("FineText publishing guide")
    let link = app.textFields["reference.link"]
    link.tap()
    link.typeText("https://finetext.app")
    app.buttons["Add"].tap()
    let source = element("reference.FineText publishing guide")
    XCTAssertTrue(source.waitForExistence(timeout: 5))
    source.tap()
    XCTAssertTrue(app.buttons["Edit Reference…"].waitForExistence(timeout: 5))
    capture("Reference preview")
    app.buttons["Edit Reference…"].tap()
    XCTAssertTrue(app.navigationBars["Edit Reference"].waitForExistence(timeout: 5))
    app.buttons["Cancel"].tap()
    source.press(forDuration: 0.8)
    XCTAssertTrue(app.buttons["Check Reference"].waitForExistence(timeout: 5))
    capture("Check a reference")
  }

  func testDraftTools() throws {
    try launch()
    _ = openDraft()
    openTool("References")
    XCTAssertTrue(app.navigationBars["References"].waitForExistence(timeout: 5))
    app.buttons["Add Reference"].firstMatch.tap()
    let field = app.textFields["reference.title"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("Launch notes")
    app.buttons["Add"].tap()
    XCTAssertTrue(element("reference.Launch notes").waitForExistence(timeout: 5))
    capture("References")
    app.buttons["Done"].tap()
    openTool("Check Writing")
    XCTAssertTrue(app.navigationBars["Check Writing"].waitForExistence(timeout: 5))
    capture("Check writing")
    app.buttons["Cancel"].tap()
    app.buttons["Draft Actions"].tap()
    app.buttons["Version History"].tap()
    XCTAssertTrue(app.navigationBars["Version History"].waitForExistence(timeout: 5))
    app.buttons["Done"].tap()
  }

  private func openTool(_ name: String) {
    if !isPad { app.buttons["Draft Actions"].tap() }
    XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 5))
    app.buttons[name].firstMatch.tap()
  }
}
