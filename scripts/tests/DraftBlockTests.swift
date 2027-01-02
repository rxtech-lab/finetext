import AppKit
import SwiftData
import SwiftUI

@MainActor enum DraftBlockTests {
  static func run(png: Data, file: URL, directory: URL) async throws {
    precondition(FineTextSession.current == .empty)
    func trigger(_ text: String) -> NSRange? {
      DraftBlockCommand.trigger(in: text as NSString, caret: text.utf16.count)
    }
    precondition(trigger("https://example.com/image") == nil && trigger("file/name") == nil)
    precondition(trigger("A 😀 /h2") == NSRange(location: 5, length: 3))
    precondition(trigger("/text\n") == nil)
    precondition(DraftBlockCommand.matching("h2") == [.text(.heading2)])
    precondition(DraftBlockCommand.matching("img").first == .image)
    precondition(DraftBlockCommand.matching("media") == [.media])

    let editor = RichDraftTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 400))
    editor.isRichText = true
    let storage = editor.textStorage!
    let controller = RichDraftEditorController()
    controller.textView = editor
    editor.editorController = controller
    func load(_ markdown: String) {
      storage.setAttributedString(DraftMarkdown.attributedString(fromMarkdown: markdown))
    }
    func block(_ location: Int) -> DraftBlock { DraftBlock(in: storage, at: location) }
    func document() -> DraftEditorDocument { DraftEditorDocument(storage) }

    load("First\n/h2\nLast")
    editor.insertTextBlock(.heading2, replacing: NSRange(location: 6, length: 3))
    let emptyHeading = document().render()
    precondition(DraftBlock(in: emptyHeading, at: 6).style == .heading2 && emptyHeading.string == "First\n\nLast")
    editor.insertText("Title", replacementRange: editor.selectedRange())
    precondition(document().markdown == "First\n## Title\nLast")
    editor.performBlockAction(.up, on: block(6))
    precondition(document().markdown == "## Title\nFirst\nLast")
    editor.performBlockAction(.duplicate, on: block(0))
    precondition(document().markdown == "## Title\n## Title\nFirst\nLast")
    editor.performBlockAction(.delete, on: block(0))
    editor.performBlockAction(.down, on: block(0))
    precondition(document().markdown == "First\n## Title\nLast")
    editor.performBlockAction(.turnInto(.blockquote), on: block(6))
    precondition(document().markdown == "First\n> Title\nLast")
    editor.performBlockAction(.moveTo(block(0)), on: block(12))
    precondition(document().markdown == "Last\nFirst\n> Title")
    editor.performBlockAction(.moveTo(block(11)), on: block(0))
    precondition(document().markdown == "First\n> Title\nLast")
    let fence = String(repeating: "\u{60}", count: 3)
    load("\(fence)\nlet a = 1\nlet b = 2\n\(fence)\n**After**")
    precondition(block(11) == block(0))
    editor.performBlockAction(.down, on: block(11))
    precondition(document().markdown == "**After**\n\(fence)\nlet a = 1\nlet b = 2\n\(fence)")

    let store = directory.appending(path: "blocks.store")
    let container = StudioPersistence.makeContainer(url: store).container
    let context = container.mainContext
    let draft = ContentDraft(originalText: "A **forest** at dawn\nNext")
    context.insert(draft)
    load(draft.originalText)
    editor.setSelectedRange(NSRange(location: 2, length: 6))
    controller.openMedia(.generate, usingSelection: true)
    let request = controller.mediaRequest!
    precondition(request.prompt == "forest" && request.location == 16)
    let model = ModelRef(providerID: UUID(), modelID: "codex-image")
    let fixture = LiveWorkflowStepExecutor(textGenerator: { _, _ in preconditionFailure("Unexpected text request") },
      imageGenerator: { prompt, ratio, selected in
        precondition(prompt.trimmed == "forest" && ratio == "9:16" && selected == model)
        return png
      })
    let generated = try await DraftLibraryImage.generate(prompt: request.prompt, draftID: draft.id, model: model,
                                                         ratio: "9:16", executor: fixture)
    precondition(generated.data == png && generated.source == .fineTextImage)
    let image = try await DraftLibraryImage.generate(prompt: request.prompt, draftID: draft.id, model: nil,
                                                     ratio: "1:1", executor: MockStepExecutor(sourceFileURL: file))
    precondition(image.data == png && image.source == .filmStudio && image.assetID == "asset_1")
    let asset = try image.save(for: draft.id, in: context, assets: [])
    let duplicate = try image.save(for: draft.id, in: context, assets: [asset])
    precondition(asset.id == duplicate.id && asset.mimeType == "image/png")
    let attachment = DraftEditorDocument.image(image.data, block: .body)!
    precondition(controller.insert(attachment, for: request))
    precondition(editor.string == "A forest at dawn\n\u{FFFC}\nNext")
    precondition(document().markdown.hasPrefix("A **forest** at dawn\n![Image][finetext-"))
    draft.originalText = document().markdown
    draft.replaceInlineImages(document().images)
    editor.performBlockAction(.up, on: block(17))
    precondition(editor.string == "\u{FFFC}\nA forest at dawn\nNext" && document().images.values.first == png)
    editor.performBlockAction(.delete, on: block(0))
    draft.originalText = document().markdown
    draft.replaceInlineImages(document().images)
    try context.save()
    precondition(draft.inlineImages.isEmpty && asset.fileExists())

    let reopened = StudioPersistence.makeContainer(url: store).container
    let assets = try reopened.mainContext.fetch(FetchDescriptor<MediaAsset>())
    precondition(assets.count == 1 && assets.first?.id == asset.id)
    let bytes = try Data(contentsOf: assets[0].localURL())
    precondition(bytes == png)
    load("BeforeAfter")
    editor.setSelectedRange(NSRange(location: 6, length: 0))
    controller.openMedia(.library)
    let reuse = controller.mediaRequest!
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    precondition(controller.insert(DraftEditorDocument.image(bytes, block: .body)!, for: reuse))
    precondition(editor.string == "Before\n\u{FFFC}\nAfter" && editor.selectedRange().location == 9)
    controller.revision = UUID()
    precondition(!controller.insert(attachment, for: reuse))

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setData(png, forType: .png)
    var pastes: [Data] = []
    editor.onPasteImages = { pastes += $0 }
    load("Before")
    editor.setSelectedRange(NSRange(location: 6, length: 0))
    precondition(editor.pasteContents(of: board))
    precondition(editor.string == "Before\n\u{FFFC}\n" && pastes == [png])
    print("PASS: slash filtering, block edits, selection generation, image persistence, library reuse and paste")
    try await checkBackgroundMedia(png, draft: draft, context: context)
    try await checkFlowcy(png)
    verifyFlowcyStreamErrors()
    try await verifyFlowcyChatImages()
    try await checkVideo(draft, context, directory, png)
  }

  static func checkFlowcy(_ png: Data) async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [EmailAPIProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel(); EmailAPIProtocol.handler = nil }
    var retryKey: String?
    EmailAPIProtocol.handler = { request in
      precondition(request.value(forHTTPHeaderField: "X-Flowcy-Require-Subscription") == "true")
      if request.url?.path == "/api/v1/models" {
        let catalog = """
        {"models":[{"id":"writer","capability":"text","provider":"test","displayName":"Writer"},
        {"id":"google-image","provider":"google","displayName":"Photo","capability":"image","isDefault":true},
        {"id":"gateway-image","provider":"gateway","displayName":"Art","capability":"image"}]}
        """
        return (200, [:], Data(catalog.utf8))
      }
      precondition(request.url?.path == "/api/v1/ai/images" && request.httpMethod == "POST")
      let key = request.value(forHTTPHeaderField: "Idempotency-Key")!
      if request.value(forHTTPHeaderField: "Authorization") == "Bearer expired" {
        retryKey = key
        return (401, [:], Data())
      }
      precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh" && retryKey == key)
      let body = try JSONSerialization.jsonObject(with: StudioWorkflowTests.readRequestBody(request)) as! [String: Any]
      precondition(body["prompt"] as? String == "forest" && body["n"] as? Int == 1)
      if body["model"] as? String == "google-image" {
        precondition(body["aspectRatio"] as? String == "9:16" && body["size"] == nil)
      } else {
        precondition(body["model"] as? String == "gateway-image" && body["size"] as? String == "1024x1536")
        precondition(body["aspectRatio"] == nil)
      }
      return (200, [:], Data("{\"images\":[{\"b64Json\":\"\(png.base64EncodedString())\"}]}".utf8))
    }
    let client = FlowcyImages(baseURL: URL(string: "https://fixture.invalid")!, session: session,
                              token: { $0 ? "fresh" : "expired" })
    let models = try await client.models()
    precondition(models.map(\.id) == ["google-image", "gateway-image"])
    for model in models {
      let image = try await client.generate(prompt: "forest", model: model, ratio: "9:16")
      precondition(image.data == png)
    }
    print("PASS: Flowcy image catalog, provider sizing, pinned model, token refresh and idempotency")
  }

  static func checkVideo(_ draft: ContentDraft, _ context: ModelContext, _ directory: URL, _ png: Data) async throws {
    precondition(DraftBlockCommand.matching("video").first == .video)
    precondition(DraftBlockCommand.matching("motion").first == .motion)
    let film = FilmFixture.film
    try FileManager.default.createDirectory(at: film, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: film) }
    try Data([1, 2, 3]).write(to: film.appending(path: "video.mp4"))
    let cloud = DraftLibraryVideo.input(prompt: "Slow pan\n\nDraft", draftID: draft.id,
                                        design: .filmModel("cloud/action"), ratio: "9:16", seconds: 8)
    let director = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: MockFilmStudioTransport(tempDir: directory)),
      textGenerator: { _, _ in preconditionFailure() }, imageGenerator: { _, _, _ in preconditionFailure() })
    let take = try await DraftLibraryVideo.generate(cloud, executor: director)
    precondition(take.generated?.filmStudioAssetID == "video:take" && take.generated?.width == 720)
    let designer = ModelRef(providerID: UUID(), modelID: "design-model")
    let motion = DraftLibraryVideo.input(prompt: "Paper city", draftID: draft.id,
                                         design: .motion(designer), ratio: "16:9", seconds: 30)
    precondition(motion.step.usesMotionAgent && !motion.step.includesMusic && !motion.step.includesNarration)
    let transport = AgentFilmTransport(film: film)
    await transport.setRejectFrame(false)
    let template = DraftLibraryVideo.input(prompt: "Paper city", draftID: draft.id,
                                           design: .template, ratio: "16:9", seconds: 15)
    let animator = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport),
      textGenerator: { prompt, model in
        precondition(model == designer && prompt.contains("Paper city"))
        return (StudioWorkflowTests.motionSample, "design-model", nil)
      }, imageGenerator: { _, _, _ in preconditionFailure() })
    let local = try await DraftLibraryVideo.generate(template, executor: animator)
    precondition(local.url == nil && local.generated?.fileExtension == MediaAsset.liveMotionExtension)
    let automatic = DraftLibraryVideo.input(prompt: "Paper city", draftID: draft.id,
                                            design: .motion(designer), ratio: "16:9", seconds: nil)
    precondition(automatic.step.videoLength == .auto && automatic.step.durationSeconds == nil)
    let timedTemplate = DraftLibraryVideo.input(prompt: "Paper city", draftID: draft.id, design: .template,
                                                ratio: "16:9", seconds: nil, options: .init(timingModel: designer))
    let planner = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport),
      textGenerator: { prompt, model in
        precondition(model == designer)
        if prompt.contains("Choose the film duration") {
          return (#"{"concept":"Paper city","durationSeconds":137}"#, "design-model", nil)
        }
        if prompt.contains("You are the art director") { return (MotionDesignTests.look, "design-model", nil) }
        guard let clip = prompt.firstMatch(of: /Design clip (\d+) of 4/) else { preconditionFailure(prompt) }
        return (MotionDesignTests.sharedBody(Int(clip.1)!), "design-model", nil)
      }, imageGenerator: { _, _, _ in preconditionFailure() })
    for input in [automatic, timedTemplate] {
      let timed = try await DraftLibraryVideo.generate(input, executor: planner)
      let preview = try JSONDecoder().decode(LiveMotion.self, from: timed.generated!.rawData!)
      precondition(preview.film.seconds == 137)
    }
    let custom = DraftLibraryVideo.input(prompt: "Paper city", draftID: draft.id, design: .motion(designer),
                                         ratio: "16:9", seconds: VideoLength.parse("12:30"))
    precondition(custom.step.videoLength == .custom && custom.step.videoSeconds == 750)
    precondition(cloud.step.videoSeconds == 8 && cloud.step.supportsVideoDuration)
    print("PASS: Draft videos use the planned length beyond 90 seconds and accept long custom targets")
    let activity = AgentActivity.Key(runID: motion.runID, stepID: motion.step.id)
    AgentActivity.shared.begin(activity)
    let result = try await AgentActivity.$current.withValue(activity) {
      try await DraftLibraryVideo.generate(motion, executor: animator)
    }
    precondition(AgentActivity.shared.previews[activity]?.animation != nil)
    AgentActivity.shared.discard(activity)
    let silent = try result.save(for: draft.id, in: context)
    precondition(silent.isLiveMotion && silent.filmStudioAssetID == "remotion:item" && silent.fileExists())
    try Data([1, 2, 3]).write(to: film.appending(path: "audio.wav"))
    let voiced = DraftLibraryVideo.input(prompt: "Paper city", draftID: draft.id, design: .motion(designer),
      ratio: "16:9", seconds: 30, options: .init(narration: true, music: true, language: "es", style: "Watercolor"))
    let studio = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport),
      textGenerator: { prompt, model in
        if prompt.contains("Plan its story") {
          precondition(model == designer && prompt.contains("Spanish") && prompt.contains("Watercolor"))
          return (#"{"concept":"Paper city","voice":"Calm","narration":"Hola","music":"Test"}"#, "design-model", nil)
        }
        if prompt.contains("MyComposition") {
          precondition(prompt.contains("Spanish") && prompt.contains("Watercolor"))
          return (StudioWorkflowTests.motionSample, "design-model", nil)
        }
        precondition(prompt.contains("Draft media for context") && !prompt.contains("finetext-"))
        return ("Post", "design-model", nil)
      }, imageGenerator: { _, _, _ in preconditionFailure() })
    let sound = try await DraftLibraryVideo.generate(voiced, executor: studio)
    let live = try sound.save(for: draft.id, in: context)
    let saved = LiveMotion(contentsOf: live.localURL())!
    let priorClips = await transport.clips
    precondition(priorClips.isEmpty && live.isLiveMotion && saved.assetIDs.count == 2)
    precondition(saved.film.clips.contains { $0.lane == .music } && saved.film.clips.contains { $0.lane == .narration })
    precondition(saved.film.files.values.allSatisfy { FileManager.default.fileExists(atPath: $0.path) && $0.lastPathComponent != "audio.wav" })
    let id = UUID().uuidString
    let original = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.x, .linkedin])
    let x = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, modelRef: designer)
    let linked = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .linkedin, modelRef: designer)
    let draftPost = ContentDraft(originalText: "Look here\n" + DraftImageReference.marker(id) + "\n" + DraftVideoReference.marker(live.id),
                                 enabledPlatforms: [.x, .linkedin])
    context.insert(draftPost)
    draftPost.replaceInlineImages([id: png])
    let engine = WorkflowExecutionEngine(context: context, executor: studio)
    let run = try engine.createRun(for: draftPost, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: [original, split, x, linked]))
    let posts = try await engine.execute(run: run, originalText: draftPost.textMarkdown, storageHealth: .persistent)
    let inputs = run.result(for: original.id)!.outputMediaAssetIDs
    precondition(inputs.count == 2 && inputs.last == live.id)
    precondition(posts.count == 2 && posts[0].mediaAssetIDs == posts[1].mediaAssetIDs)
    precondition(posts[0].mediaAssetIDs.count == 2 && posts[0].mediaAssetIDs.first == inputs.first && posts[0].mediaAssetIDs.last != live.id)
    let placed = await transport.clips
    precondition(placed.count == 3 && placed.contains { $0.hasPrefix("music:") } && placed.contains { $0.hasPrefix("narration:") })
    draftPost.originalText = "Look here\n" + DraftImageReference.marker(id)
    try await engine.execute(run: run, originalText: draftPost.textMarkdown, storageHealth: .persistent)
    precondition(engine.outputConflict != nil && posts.allSatisfy { $0.mediaAssetIDs.count == 2 })
    let removed = try await engine.execute(run: run, originalText: draftPost.textMarkdown, storageHealth: .persistent, scope: .step(original.id))
    precondition(removed.count == 2 && removed.allSatisfy { $0.mediaAssetIDs == [inputs[0]] })
    draftPost.originalText += "\n" + DraftVideoReference.marker(live.id)
    let restored = try await engine.execute(run: run, originalText: draftPost.textMarkdown, storageHealth: .persistent, scope: .step(original.id))
    let reused = await transport.clips
    precondition(restored.count == 2 && restored.allSatisfy { $0.mediaAssetIDs.count == 2 } && reused == placed)
    print("PASS: motion model, style, language, live soundtrack, draft references and one render across posts and reruns")
    let asset = try take.save(for: draft.id, in: context)
    checkInlinePlayer(asset)
    let editor = RichDraftTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 400))
    editor.isRichText = true
    editor.string = "BeforeAfter"
    precondition(editor.insertMediaBlock(DraftEditorDocument.video(id: asset.id, asset: asset), at: 6))
    let document = DraftEditorDocument(editor.textStorage!)
    precondition(document.images.isEmpty && document.markdown == "Before\n\(DraftVideoReference.marker(asset.id))\nAfter")
    draft.originalText = document.markdown
    try context.save()
    precondition(draft.textMarkdown == "Before\n\nAfter")
    precondition(draft.exportMarkdown().contains("[Video in FineText Media Library]"))
    precondition(!draft.exportMarkdown().contains(asset.id.uuidString))
    precondition(DraftImageReference.keepingImages(of: draft.originalText, in: "Changed") ==
      "Changed\n\n\(DraftVideoReference.marker(asset.id))")
    let rendered = document.render(video: { $0 == asset.id ? asset : nil })
    precondition(rendered.string == "Before\n\u{FFFC}\nAfter" && DraftEditorDocument(rendered).markdown == draft.originalText)
    precondition(DraftEditorDocument(document.render()).markdown == document.markdown)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    editor.selectAll(nil)
    precondition(editor.writeSelection(to: board, types: [.string]))
    editor.string = ""
    precondition(editor.pasteContents(of: board) && DraftEditorDocument(editor.textStorage!).markdown == document.markdown)
    editor.setSelectedRange(NSRange(location: 7, length: 1))
    precondition(editor.writeSelection(to: board, types: [.string]))
    editor.string = "BeforeAfter"
    editor.setSelectedRange(NSRange(location: 6, length: 0))
    precondition(editor.pasteContents(of: board) && DraftEditorDocument(editor.textStorage!).markdown == document.markdown)
    board.clearContents()
    board.writeObjects([asset.localURL() as NSURL])
    editor.string = "BeforeAfter"
    editor.setSelectedRange(NSRange(location: 6, length: 0))
    editor.pasteVideo = { url in url == asset.localURL() ? asset : nil }
    precondition(editor.pasteContents(of: board) && DraftEditorDocument(editor.textStorage!).markdown == document.markdown)
    print("PASS: Film Studio video model, live motion routing, stored movie, missing file reference and clipboard")
  }
}

extension DraftBlockTests {
  static func checkInlinePlayer(_ asset: MediaAsset) {
    let editor = RichDraftTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 800))
    let storage = editor.textStorage!
    let marker = DraftVideoReference.marker(asset.id)
    let markdown = "Intro\n\(marker)\n\(marker)"
    storage.setAttributedString(DraftEditorDocument(markdown: markdown, images: [:]).render())
    var players: [NSView] = []
    var close: (() -> Void)?
    editor.player = { _, stop in
      let view = NSView()
      players.append(view)
      close = stop
      return view
    }
    editor.playVideo(asset, at: 6)
    precondition(players.count == 1 && players[0].superview === editor && players[0].frame.height > 0)
    editor.playVideo(asset, at: 8)
    let frame = players[1].frame
    precondition(players[0].superview == nil && frame.minY >= players[0].frame.maxY)
    precondition(DraftEditorDocument(storage).markdown == markdown)
    editor.insertText("Line\n", replacementRange: NSRange(location: 0, length: 0))
    editor.layoutSubtreeIfNeeded()
    precondition(players[1].frame.minY > frame.minY)
    editor.performBlockAction(.delete, on: DraftBlock(in: storage, at: 13))
    editor.layoutSubtreeIfNeeded()
    precondition(players[1].superview == nil && editor.mediaTarget(at: 11) == .video(asset.id))
    editor.playVideo(asset, at: 11)
    close?()
    precondition(players[2].superview == nil)
    print("PASS: Inline playback follows the clicked video, stops on deletion, switching or close")
  }

  static func checkMediaChoices() {
    let suite = "finetext-media-choices-" + UUID().uuidString
    let store = UserDefaults(suiteName: suite)!
    defer { store.removePersistentDomain(forName: suite) }
    precondition(DraftMediaChoices.load(from: store) == DraftMediaChoices())

    var choices = DraftMediaChoices()
    choices.video = true
    choices.imageEngine = .model
    choices.videoEngine = .studioVideo
    choices.imageModel = ModelRef(providerID: UUID(), modelID: "image")
    choices.videoID = "gemini-omni-1.1-flash"
    choices.designModel = ModelRef(providerID: UUID(), modelID: "design")
    choices.videoRatio = "1:1"
    choices.motionLength = .custom
    choices.templateLength = .preset(30)
    choices.customLength = "1:15"
    choices.modelSeconds = 10
    choices.useDraftMedia = false
    choices.options.narration = false
    choices.options.language = "ja"
    choices.options.style = "Watercolor"
    choices.save(to: store)
    let saved = DraftMediaChoices.load(from: store)
    precondition(saved == choices)

    // A choice one engine can't use is adjusted there and kept for the others.
    precondition(saved.ratio(for: .studioVideo, video: true) == "16:9" && saved.ratio(for: .motion, video: true) == "1:1")
    precondition(saved.ratio(for: .flowcy, video: false) == "16:9")
    precondition(saved.seconds(for: "gemini-omni-1.1-flash") == 10 && saved.seconds(for: "veo-3") == 8)

    store.set(Data("{}".utf8), forKey: DefaultsKey.draftMediaChoices)
    precondition(DraftMediaChoices.load(from: store) == DraftMediaChoices())
    print("PASS: Add Media remembers its last choices and adjusts ones an engine can't use")
  }

  static func checkResearch() async throws {
    let editor = RichDraftTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 400))
    editor.isRichText = true
    let storage = editor.textStorage!
    let controller = RichDraftEditorController()
    controller.textView = editor
    editor.editorController = controller
    let draft = ContentDraft(originalText: "")
    func job(_ location: Int, _ length: Int = 0) -> DraftResearchJob {
      DraftResearchJob(draftID: draft.id, editor: editor, range: NSRange(location: location, length: length), model: nil)
    }
    precondition(DraftBlockCommand.trigger(in: "a@b", caret: 2, prefix: "@") == nil)
    let command = DraftBlockCommand.trigger(in: "😀 @", caret: 4, prefix: "@")!
    precondition(command == NSRange(location: 3, length: 1))
    storage.setAttributedString(DraftMarkdown.attributedString(fromMarkdown: "😀 @\n**Next**"))
    editor.setSelectedRange(NSRange(location: 4, length: 0))
    controller.commandMenu = DraftCommandMenu(range: command, items: [.research], anchor: .zero)
    controller.choose(.research)
    precondition(controller.researchRequest?.range == NSRange(location: 3, length: 0))
    precondition(editor.string == "😀 \nNext")
    let insertion = job(3)
    let before = DraftEditorDocument(storage).markdown
    editor.showPendingMedia([], research: [insertion])
    let block = editor.subviews.compactMap { $0 as? NSHostingView<DraftResearchBlock> }.first!
    precondition(block.frame.height == DraftResearchBlock.height && DraftEditorDocument(storage).markdown == before)
    block.rootView.open()
    precondition(controller.researchActivity === insertion)
    editor.showPendingMedia([])
    precondition(insertion.apply("A [source](https://example.org/)", in: editor))
    precondition(editor.string == "😀 \nA source\nNext" && DraftEditorDocument(storage).markdown.hasSuffix("**Next**"))

    storage.setAttributedString(DraftMarkdown.attributedString(fromMarkdown: "One word, word."))
    let selection = NSRange(location: 10, length: 4)
    editor.setSelectedRange(selection)
    controller.commandMenu = DraftCommandMenu(range: selection, items: [.research], anchor: .zero, selection: selection)
    controller.choose(.research)
    precondition(controller.researchRequest?.range == selection && editor.string == "One word, word.")
    let edit = job(10, 4)
    editor.insertText("😀 ", replacementRange: NSRange(location: 0, length: 0))
    editor.setSelectedRange(NSRange(location: 3, length: 0))
    precondition(edit.apply("answer", in: editor))
    precondition(editor.string == "😀 One word, answer.", editor.string)
    precondition(editor.selectedRange().location == 3, String(describing: editor.selectedRange()))
    let conflict = job(13, 6)
    editor.insertText("X", replacementRange: NSRange(location: 15, length: 1))
    precondition(!conflict.apply("stale", in: editor) && editor.string == "😀 One word, anXwer.")

    let active = job(0)
    let first = WritingSource(title: "First", url: URL(string: "https://example.org/1")!, passage: "Fact one")
    let second = WritingSource(title: "Second", url: URL(string: "https://example.org/2")!, passage: "Fact two")
    let evidence = EvidenceClient(search: { query in query.contains("steer") ? [first, second] : [first] })
    var oldStream: (@MainActor @Sendable (String) -> Void)?
    active.send("initial", evidence: evidence) { _, stream in
      oldStream = stream
      stream("Partial")
      try await Task.sleep(for: .seconds(5))
      return "obsolete"
    } finish: { _ in preconditionFailure("Superseded result") }
    for _ in 0..<100 where oldStream == nil { try await Task.sleep(for: .milliseconds(10)) }
    precondition(active.rounds.last?.text == "Partial")
    let response: String = try await withCheckedThrowingContinuation { continuation in
      active.send("steer", evidence: evidence) { prompt, stream in
        precondition(["initial", "steer", "Partial", "Fact one", "Fact two"].allSatisfy { prompt.contains($0) })
        oldStream?("late")
        stream("Current")
        precondition(active.rounds.last?.text == "Current")
        return "Current"
      } finish: { continuation.resume(with: $0) }
    }
    active.stop("Done")
    precondition(response == "Current" && active.sources.count == 2)
    draft.saveReference(DraftReference(title: "My title", url: first.url.absoluteString))
    active.storeSources(in: draft)
    precondition(draft.references.count == 2 && draft.references.first?.title == "My title")
    precondition(draft.references.last?.addedBy == .agent && draft.references.last?.quote == second.passage)
    print("PASS: Research commands, inline preview, steering, stale edits, source storage and deduplication")
  }

  static func checkMediaPlaceholders() {
    let editor = RichDraftTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 400))
    let storage = editor.textStorage!
    let layout = editor.layoutManager!
    let markdown = "Intro\n**After**"
    storage.setAttributedString(DraftMarkdown.attributedString(fromMarkdown: markdown))
    func job(_ offset: Int, _ media: DraftMediaLayout = .video) -> DraftMediaJob {
      let request = DraftMediaRequest(source: .generate, video: media == .video, motion: false, prompt: "Test",
                                      location: offset, revision: UUID())
      return DraftMediaJob(draftID: UUID(), editor: editor, request: request, prompt: request.prompt, layout: media)
    }
    func lastLine() -> CGFloat {
      layout.lineFragmentUsedRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil).minY
    }
    func placeholder(_ job: DraftMediaJob) -> NSRect {
      editor.subviews.compactMap { $0 as? NSHostingView<DraftMediaPlaceholder> }
        .first { $0.rootView.job === job }!.frame
    }
    let before = lastLine()
    let first = job(5)
    editor.showPendingMedia([first])
    let videoFrame = placeholder(first)
    let gap = lastLine() - before
    precondition(videoFrame.height == DraftVideoCard.height(for: videoFrame.width))
    precondition(gap > 0 && DraftEditorDocument(storage).markdown == markdown)
    let preview = NSView()
    editor.player = { source, _ in
      guard case .live(let job) = source, job === first else { preconditionFailure() }
      return preview
    }
    first.lastPreview = FilmPreview(width: 640, height: 360, fps: 30, seconds: 8,
      animation: StudioWorkflowTests.motionSample, cuts: [], audio: [], visuals: [])
    editor.playPreview(first)
    precondition(preview.superview === editor && preview.frame == videoFrame && lastLine() == before + gap)
    editor.stopVideo()
    precondition(preview.superview == nil && lastLine() == before + gap)
    editor.playPreview(first)
    let second = job(5, .image(aspectRatio: "1:1"))
    editor.showPendingMedia([first, second])
    precondition(placeholder(second).minY >= preview.frame.maxY && placeholder(second).height == 440)
    precondition(lastLine() >= placeholder(second).maxY)
    editor.showPendingMedia([])
    precondition(preview.superview == nil && lastLine() == before && DraftEditorDocument(storage).markdown == markdown)
    editor.showPendingMedia([first])
    editor.insertText("Hi\n", replacementRange: NSRange(location: 0, length: 0))
    precondition(first.anchor.location == 8 && lastLine() > before + gap)
    editor.layoutSubtreeIfNeeded()
    let movedFrame = placeholder(first)
    let afterEdit = lastLine()
    let id = UUID()
    precondition(first.anchor.apply(DraftEditorDocument.video(id: id, asset: nil), in: editor))
    editor.showPendingMedia([])
    precondition(DraftEditorDocument(storage).markdown == "Hi\nIntro\n\(DraftVideoReference.marker(id))\n**After**")
    precondition(lastLine() == afterEdit && layout.attachmentSize(forGlyphAt: 9) == movedFrame.size)

    for size in [CGSize(width: 160, height: 90), CGSize(width: 150, height: 100),
                 CGSize(width: 100, height: 100), CGSize(width: 90, height: 160)] {
      storage.setAttributedString(DraftMarkdown.attributedString(fromMarkdown: markdown))
      let image = job(5, .image(size))
      editor.showPendingMedia([image])
      let frame = placeholder(image)
      precondition(frame.height == min(440, frame.width * size.height / size.width))
      precondition(DraftEditorDocument(storage).markdown == markdown)
      let below = lastLine()
      let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
      let data = bitmap.representation(using: .png, properties: [:])!
      precondition(image.anchor.apply(DraftEditorDocument.image(data, block: .body)!, in: editor))
      editor.showPendingMedia([])
      precondition(lastLine() == below && layout.attachmentSize(forGlyphAt: 6) == frame.size)
      precondition(layout.lineFragmentUsedRect(forGlyphAt: 6, effectiveRange: nil).minY == frame.minY)
    }
    // Media before the first line must stay in view and push the text down.
    storage.setAttributedString(DraftMarkdown.attributedString(fromMarkdown: markdown))
    let top = job(0)
    editor.showPendingMedia([top])
    let firstLine = layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil).minY + editor.textContainerOrigin.y
    precondition(placeholder(top).minY >= 0 && firstLine >= placeholder(top).maxY)
    precondition(editor.frame.height >= layout.usedRect(for: editor.textContainer!).maxY + editor.textContainerOrigin.y)
    editor.showPendingMedia([])
    print("PASS: Image and video placeholders match final attachment heights and keep following text in place")
  }

  static func checkBackgroundMedia(_ png: Data, draft: ContentDraft, context: ModelContext) async throws {
    checkMediaChoices()
    checkMediaPlaceholders()
    try await checkResearch()
    let editor = RichDraftTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 400))
    editor.isRichText = true
    let controller = RichDraftEditorController()
    controller.textView = editor
    editor.editorController = controller
    let storage = editor.textStorage!
    storage.setAttributedString(DraftMarkdown.attributedString(fromMarkdown: "Intro\n**After**"))
    editor.setSelectedRange(NSRange(location: 5, length: 0))
    controller.openMedia(.generate)
    let job = DraftMediaJob(draftID: UUID(), editor: editor, request: controller.mediaRequest!, prompt: "Art", layout: .image(aspectRatio: "1:1"))
    controller.mediaRequest = nil
    precondition(DraftEditorDocument(storage).markdown == "Intro\n**After**")
    editor.insertText("😀 ", replacementRange: NSRange(location: 0, length: 0))
    precondition(job.anchor.location == 8)
    editor.setSelectedRange(NSRange(location: 3, length: 0))
    let image = DraftEditorDocument.image(png, block: .body)!
    precondition(job.anchor.apply(image, in: editor))
    precondition(editor.string == "😀 Intro\n\u{FFFC}\nAfter" && editor.selectedRange().location == 3)
    precondition(DraftEditorDocument(storage).markdown.hasSuffix("**After**"))
    editor.performBlockAction(.duplicate, on: DraftBlock(in: storage, at: 9))
    guard let item = editor.refineItem(at: 11) else { preconditionFailure() }
    editor.refineMedia(item)
    let request = controller.mediaRequest!
    precondition(request.target == .image(png) && !request.video && request.location == 11)
    let edit = DraftMediaAnchor(editor: editor, request: request)
    let other = DraftEditorDocument.image(png, block: .body)!
    editor.insertText("B", replacementRange: NSRange(location: 0, length: 0))
    precondition(edit.apply(other, in: editor))
    precondition(DraftEditorDocument(storage).images.count == 2)
    editor.refineMedia(editor.refineItem(at: 12)!)
    let deleted = DraftMediaAnchor(editor: editor, request: controller.mediaRequest!)
    editor.performBlockAction(.delete, on: DraftBlock(in: storage, at: 12))
    precondition(!deleted.apply(other, in: editor) && DraftEditorDocument(storage).images.count == 1)
    let id = UUID()
    storage.setAttributedString(DraftEditorDocument.video(id: id, asset: nil))
    editor.refineMedia(editor.refineItem(at: 0)!)
    precondition(controller.mediaRequest?.target == .video(id) && controller.mediaRequest?.video == true)
    let video = DraftMediaJob(draftID: UUID(), editor: editor, request: controller.mediaRequest!, prompt: "Color", layout: .video)
    editor.showPendingMedia([video])
    precondition(editor.layoutManager?.delegate == nil)
    let film = FilmPreview(width: 640, height: 360, fps: 30, seconds: 8, animation: StudioWorkflowTests.motionSample,
                           cuts: [], audio: [], visuals: [])
    let original = FilmStudioClient.EditableComposition(video: .init(kind: .video, filmID: "film", sourceID: "remotion:first"),
      source: StudioWorkflowTests.motionSample, width: 640, height: 360, fps: 30, seconds: 8)
    let edited = try original.refined(with: original.source.replacingOccurrences(of: "window", with: "door"),
                                      instructions: "Change the text", visuals: [])
    let source = try edited.source()
    precondition(source.contains("door") && !source.contains("window") && original.source.contains("window"))
    precondition(edited.width == 640 && edited.seconds == 8 && edited.fps == 30)
    do {
      _ = try original.refined(with: "invalid", instructions: "Fail", visuals: [])
      preconditionFailure()
    } catch FilmStudioError.invalidComposition {}
    let live = LiveMotion(film: film, poster: png)
    let payload = GeneratedMediaPayload(kind: .video, title: "Revision", sourceURL: nil,
      rawData: try JSONEncoder().encode(live), fileExtension: MediaAsset.liveMotionExtension,
      mimeType: "application/vnd.finetext.motion+json", source: .filmStudio, durationSeconds: 8,
      filmStudioDocumentID: "film", filmStudioAssetID: "remotion:second")
    let revision = DraftLibraryVideo(url: nil, title: payload.title, generated: payload)
    let saved = try revision.save(for: draft.id, in: context)
    let next = try revision.save(for: draft.id, in: context)
    precondition(saved.id != next.id && saved.localURL() != next.localURL())
    precondition(LiveMotion(contentsOf: saved.localURL())?.film == film)
    let poster = await MediaVideoPoster.load(saved.localURL())
    precondition(poster?.duration == 8)
    video.start { pending in
      precondition(AgentActivity.shared.isLive(pending.activity))
      await AgentActivity.show(film)
      precondition(pending.preview == film && job.preview == nil)
      precondition(pending.progress(at: .now) < 100 && job.progress(at: .distantFuture) < 100)
    }
    controller.mediaRequest = nil
    await video.task?.value
    precondition(video.preview == film && !AgentActivity.shared.isLive(video.activity))
    precondition(AgentActivity.shared.previews[video.activity] == nil && video.task == nil)
    job.start { _ in precondition(Task.isCancelled) }
    job.task?.cancel()
    await job.task?.value
    precondition(job.task == nil && !AgentActivity.shared.isLive(job.activity))
    precondition(DraftMovieEdit(start: 0, end: 4, speed: 2).valid(duration: 4))
    precondition(!DraftMovieEdit(start: 4, end: 2).valid(duration: 4))
    print("PASS: draft generation anchors, right-click refinement, duplicate safety, deletion and scoped preview")
  }
}
