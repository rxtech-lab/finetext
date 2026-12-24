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
    XCTAssertTrue(app.staticTexts["Demo session"].waitForExistence(timeout: 20))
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
