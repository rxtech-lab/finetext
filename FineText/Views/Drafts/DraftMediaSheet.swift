import SwiftUI
import UniformTypeIdentifiers

struct DraftMediaSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(ProviderStore.self) private var providers
  @Environment(\.dismiss) private var dismiss
  let draft: ContentDraft
  let request: DraftMediaRequest
  let controller: RichDraftEditorController

  @State private var source: DraftMediaRequest.Source
  @State private var prompt: String
  @State private var choices: DraftMediaChoices
  @State private var video: Bool
  @State private var model: ModelRef?
  @State private var imageEngine: Engine
  @State private var videoEngine: Engine
  @State private var imageModels: [FlowcyImages.Model] = []
  @State private var videoModels: [FilmGenerationModel] = []
  private typealias Engine = DraftMediaChoices.Engine
  private typealias Length = DraftMediaChoices.Length
  private var options: DraftVideoOptions { choices.options }
  private var selectedDesigner: ModelRef? { choices.designModel ?? studio.workspace.preferences.agent(for: .flowStep) }
  private var needsSound: Bool { options.narration || options.music }
  @State private var catalogError: String?
  @State private var refresh = 0
  @State private var signingIn = false

  private var engine: Engine { video ? videoEngine : imageEngine }
  private var installed: Bool { FilmStudioInstallation.shared.installed }
  private var flowcy: FlowcyImages {
    FlowcyImages { [account = providers.flowcy] refresh in try await account.accessToken(forceRefresh: refresh) }
  }
  private var imageModel: FlowcyImages.Model? {
    imageModels.first { $0.id == choices.imageID } ?? imageModels.first { $0.isDefault == true } ?? imageModels.first
  }
  private var videoModel: FilmGenerationModel? {
    videoModels.first { $0.id == choices.videoID } ?? videoModels.first { $0.isDefault == true } ?? videoModels.first
  }
  private var videoID: String { videoModel?.id ?? choices.videoID ?? "" }
  private var ratio: String { choices.ratio(for: engine, video: video) }
  private var modelSeconds: Int { choices.seconds(for: videoID) }
  private var engineChoice: Binding<Engine> {
    Binding(get: { engine }, set: {
      if video { videoEngine = $0; choices.videoEngine = $0 }
      else { imageEngine = $0; choices.imageEngine = $0 }
    })
  }
  private var ratioChoice: Binding<String> {
    Binding(get: { ratio }, set: { if video { choices.videoRatio = $0 } else { choices.imageRatio = $0 } })
  }
  private var modelDurations: [Int] { FilmGenerationModel.durations(for: videoID) }
  private var length: Length {
    switch videoEngine {
    case .motion: choices.motionLength
    case .template: choices.templateLength
    default: .preset(modelSeconds)
    }
  }
  private var seconds: Int? {
    switch length {
    case .auto: nil
    case .preset(let value): value
    case .custom: VideoLength.parse(choices.customLength)
    }
  }
  private var timingModel: ModelRef? {
    options.timingModel ?? studio.workspace.preferences.agent(for: .flowStep)
  }
  private var canGenerate: Bool {
    guard !prompt.trimmed.isEmpty else { return false }
    if video && length == .custom && seconds == nil { return false }
    switch engine {
    case .flowcy: return providers.flowcy.isSignedIn && imageModel != nil && catalogError == nil
    case .codex: return providers.codex != nil
    case .model: return model.map(providers.isAvailable) == true
    case .studioImage: return installed && providers.flowcy.isSignedIn
    case .template: return installed && (length != .auto || timingModel.map(providers.isAvailable) == true)
    case .motion:
      return installed && selectedDesigner.map(providers.isAvailable) == true && (!needsSound || providers.flowcy.isSignedIn)
    case .studioVideo:
      return installed && providers.flowcy.isSignedIn && videoModel != nil && catalogError == nil
    }
  }

  @State private var search = ""
  @State private var pickingFile = false
  @State private var failure: String?
  @State private var draftImages: [DraftLibraryImage] = []
  @State private var targeted = false
  @FocusState private var editingPrompt: Bool

  init(draft: ContentDraft, request: DraftMediaRequest, controller: RichDraftEditorController) {
    self.draft = draft
    self.request = request
    self.controller = controller
    let saved = DraftMediaChoices.load()
    _choices = State(initialValue: saved)
    _source = State(initialValue: request.source)
    // Commands that name a type win. Upload and Media Library don't name one for the Generate tab.
    _video = State(initialValue: request.video || (request.source != .generate && saved.video))
    _videoEngine = State(initialValue: request.motion ? .motion : saved.videoEngine ?? .studioVideo)
    _imageEngine = State(initialValue: saved.imageEngine ?? .flowcy)
    _model = State(initialValue: saved.imageModel)
    _prompt = State(initialValue: request.prompt)
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      Group {
        switch source {
        case .upload: upload
        case .generate: generate
        case .library: library
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      footer
    }
    .frame(minWidth: 560, idealWidth: 620, maxWidth: .infinity, minHeight: 510, idealHeight: 580, maxHeight: .infinity)
    .onAppear {
      let last = studio.workspace.preferences.lastModel(.image).flatMap { providers.isAvailable($0) ? $0 : nil }
      let other = last.flatMap { providers.isCodex($0) || providers.isFlowcy($0) ? nil : $0 }
      if model == nil { model = other }
      if choices.imageEngine == nil {
        if other != nil { imageEngine = .model }
        else if last.map(providers.isCodex) ?? (providers.codex != nil) { imageEngine = .codex }
      }
      FilmStudioInstallation.shared.refresh()
    }
    .sheet(isPresented: $signingIn) { FlowcySignInSheet { refresh += 1 } }
    .onChange(of: video) { choices.video = video }
    .onChange(of: choices) { choices.save() }
    .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image, .movie]) { result in
      do { try load(result.get(), fromLibrary: false) }
      catch { failure = error.localizedDescription }
    }
    .alert("Couldn’t insert media", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(failure ?? "") }
  }

  private var header: some View {
    ZStack {
      Text("Add Media").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
      Picker("Media source", selection: $source) {
        ForEach(DraftMediaRequest.Source.allCases, id: \.self) { tab in
          Text(tab.rawValue).tag(tab)
        }
      }
      .labelsHidden().pickerStyle(.segmented).fixedSize()
    }
    .padding(.horizontal, 20).padding(.vertical, 14)
  }

  private var footer: some View {
    HStack(spacing: 10) {
      Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 12)
      Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
      if source == .generate {
        Button("Generate & Insert", systemImage: "sparkles", action: run)
          .buttonStyle(.borderedProminent)
          // Return adds a line to the prompt.
          .keyboardShortcut(.return, modifiers: .command)
          .help("Generate and insert (⌘↩)")
          .disabled(!canGenerate)
      }
    }
    .controlSize(.large)
    .padding(.horizontal, 20).padding(.vertical, 14)
  }

  private var note: String {
    switch source {
    case .upload: "FineText saves a copy in your Media Library."
    case .generate: generationNote
    case .library: libraryIsEmpty ? "" : "Click an item to insert it at the cursor."
    }
  }

  private var upload: some View {
    VStack(spacing: 14) {
      Image(systemName: "photo.badge.plus").font(.system(size: 38, weight: .light)).foregroundStyle(.tint)
        .accessibilityHidden(true)
      Text("Drop an image or video here").font(.title3.weight(.semibold))
      Button("Choose File…") { pickingFile = true }
        .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.accentColor.opacity(targeted ? 0.1 : 0.025), in: RoundedRectangle(cornerRadius: 14))
    .overlay(RoundedRectangle(cornerRadius: 14)
      .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])))
    .contentShape(Rectangle())
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first, url.isFileURL else { return false }
      do { try load(url, fromLibrary: false) }
      catch { failure = error.localizedDescription }
      return true
    } isTargeted: { targeted = $0 }
    .padding(20)
  }

  private var generate: some View {
    Form {
      Section {
        TextEditor(text: $prompt)
          .font(.body).scrollContentBackground(.hidden)
          .frame(height: 128)
          .overlay(alignment: .topLeading) {
            if prompt.isEmpty {
              Text(video ? "Describe the scene, movement and mood" : "Describe the subject, style and mood")
                .foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false).accessibilityHidden(true)
            }
          }
          .focused($editingPrompt)
          .accessibilityLabel(video ? "Video prompt" : "Image prompt")
      } header: {
        HStack {
          Text(request.prompt.isEmpty ? "Prompt" : "Illustrate your selection")
          Spacer()
          Picker("Media type", selection: $video) {
            Text("Image").tag(false)
            Text("Video").tag(true)
          }
          .labelsHidden().pickerStyle(.segmented).fixedSize()
        }
      }

      Section {
        HStack {
          Text("Format")
          Spacer()
          DraftFormatPicker(ratio: ratioChoice, allowsSquare: engine != .studioVideo)
        }
        .accessibilityElement(children: .contain)
        if engine == .studioVideo {
          Picker("Duration", selection: Binding(get: { modelSeconds }, set: { choices.modelSeconds = $0 })) {
            ForEach(modelDurations, id: \.self) { Text("\($0)s").tag($0) }
          }
        } else if video {
          Picker(selection: engine == .motion ? $choices.motionLength : $choices.templateLength) {
            Text(VideoLength.auto.title).tag(Length.auto)
            ForEach([8, 15, 30, 60, 90], id: \.self) { Text("\($0)s").tag(Length.preset($0)) }
            Text(VideoLength.custom.title).tag(Length.custom)
          } label: {
            Text("Duration")
            if length == .auto { Text("Fits your text and any narration") }
          }
          durationDetails
        }
      }

      Section {
        Picker("Create with", selection: engineChoice) {
          ForEach(video ? [Engine.studioVideo, .motion, .template] : [.flowcy, .codex, .studioImage, .model], id: \.self) {
            Text($0.title).tag($0)
          }
        }
        modelOptions
      }

      if video {
        Section {
          TextField("Style", text: $choices.options.style, prompt: Text("Optional"), axis: .vertical).lineLimit(1...4)
          if engine != .template {
            DestinationLanguagePicker(code: $choices.options.language)
            if draft.originalText.contains("][finetext-") {
              Toggle("Reference draft media", isOn: $choices.useDraftMedia)
                .help("Use media titles and nearby text as context. Motion videos can also include compatible Film Studio takes.")
            }
          }
        }
      }

      if engine == .motion {
        Section("Sound") {
          Toggle("Narration", isOn: $choices.options.narration)
          if options.narration && providers.flowcy.isSignedIn { SpeechProviderPicker(selection: $choices.options.speechProvider) }
          Toggle("Music", isOn: $choices.options.music)
          if options.music && providers.flowcy.isSignedIn { FilmModelPicker(capability: .music, selection: $choices.options.musicModel) }
          if needsSound && !providers.flowcy.isSignedIn { signInRow }
        }
      }
    }
    .formStyle(.grouped)
    .onAppear { editingPrompt = true }
    .task(id: "\(engine.rawValue)-\(installed)-\(providers.flowcy.isSignedIn)-\(refresh)") { await loadCatalog() }
  }

  private var signInRow: some View {
    LabeledContent("Flowcy account") {
      Button("Sign In…") { signingIn = true }.disabled(!providers.flowcy.isConfigured)
    }
  }

  @ViewBuilder private var durationDetails: some View {
    if length == .auto {
      if engine == .template {
        StepModelPicker(kind: .text, purpose: .rewrite, selected: options.timingModel, inline: true,
                        label: "Timing model", defaultTitle: "Last rewrite model") { choices.options.timingModel = $0 }
        if timingModel.map(providers.isAvailable) != true {
          Text("Choose an available timing model.").foregroundStyle(.secondary)
        }
      }
    } else if length == .custom {
      TextField(text: $choices.customLength) {
        Text("Custom length")
        Text("Enter seconds, m:ss or h:mm:ss.").foregroundStyle(seconds == nil ? Color.red : Color.secondary)
      }
      .monospacedDigit()
    }
  }

  private var generationNote: String {
    switch engine {
    case .flowcy:
      if let rate = imageModel?.estimate { return "Flowcy · \(rate.pointsPerUnit.formatted()) credits per \(rate.unit)" }
      return "Image generation uses your Flowcy plan."
    case .studioVideo:
      if let model = videoModel, let rate = model.creditsPerUnit, let unit = model.unit {
        return "Film Studio · \(rate.formatted()) Flowcy credits per \(unit)"
      }
      return "Film Studio uses your Flowcy plan for this video."
    case .motion:
      return needsSound ? "Live animation. Narration and music use Flowcy credits when enabled."
                        : "Play the animation live. FineText renders a movie when a post needs it."
    case .template: return "Play the template live in your draft."
    case .studioImage: return "Film Studio uses the default image model on your Flowcy plan."
    default: return request.prompt.isEmpty ? "Saves to Media Library and inserts at the cursor." : "Inserts below the selection and keeps your text."
    }
  }

  @ViewBuilder private var modelOptions: some View {
    if video || engine == .studioImage { FilmStudioInstallButton() }
    if engine == .motion {
      StepModelPicker(kind: .text, purpose: .rewrite, selected: choices.designModel, inline: true,
                      label: "Design model", defaultTitle: "Last rewrite model") { choices.designModel = $0 }
      if selectedDesigner.map(providers.isAvailable) != true {
        Text("Choose an available design model.").foregroundStyle(.secondary)
      }
    } else if engine == .codex && providers.codex == nil {
      Label("Codex is unavailable. Install and sign in to the Codex CLI.", systemImage: "exclamationmark.triangle")
        .foregroundStyle(.secondary)
    } else if engine == .model {
      StepModelPicker(kind: .image, purpose: .image, selected: model, inline: true,
                      label: "Image model", defaultTitle: "Choose model") { model = $0; choices.imageModel = $0 }
    } else if engine == .flowcy || engine == .studioVideo || engine == .studioImage {
      if !providers.flowcy.isSignedIn {
        signInRow
      } else if engine == .flowcy || (engine == .studioVideo && installed) {
        HStack {
          if let catalogError {
            Text(catalogError).font(.callout).foregroundStyle(.secondary).lineLimit(2)
          } else if engine == .flowcy, !imageModels.isEmpty {
            Picker("Image model", selection: Binding(get: { imageModel?.id ?? "" }, set: { choices.imageID = $0 })) {
              ForEach(imageModels) { Text($0.displayName).tag($0.id) }
            }
          } else if engine == .studioVideo, !videoModels.isEmpty {
            Picker("Video model", selection: Binding(get: { videoID }, set: { choices.videoID = $0 })) {
              ForEach(videoModels) { Text($0.displayName).tag($0.id) }
            }
          } else { ProgressView("Loading models…").controlSize(.small) }
          Button("Refresh models", systemImage: "arrow.clockwise") { refresh += 1 }.labelStyle(.iconOnly)
        }
      }
    }
  }

  private func loadCatalog() async {
    catalogError = nil
    guard providers.flowcy.isSignedIn else { return }
    do {
      if engine == .flowcy {
        let models = try await flowcy.models()
        try Task.checkCancellation()
        imageModels = models
        if models.isEmpty { catalogError = "No Flowcy image models available." }
      } else if engine == .studioVideo, installed {
        let models = try await studio.filmStudio.videoModels(refresh: refresh > 0)
        try Task.checkCancellation()
        videoModels = models
      }
    } catch {
      if !Task.isCancelled { catalogError = error.localizedDescription }
    }
  }

  private var libraryIsEmpty: Bool {
    draftImages.isEmpty && !studio.mediaAssets.contains { $0.kind == .image || $0.kind.isVideoCompatible }
  }

  private var library: some View {
    let assets = studio.mediaAssets.filter {
      ($0.kind == .image || $0.kind.isVideoCompatible) && (search.trimmed.isEmpty || $0.title.localizedStandardContains(search.trimmed))
    }
    let extras = draftImages.filter { search.trimmed.isEmpty || $0.title.localizedStandardContains(search.trimmed) }
    return VStack(spacing: 14) {
      if !libraryIsEmpty {
        TextField("Search images and videos", text: $search).textFieldStyle(.roundedBorder).controlSize(.large)
      }
      if assets.isEmpty && extras.isEmpty {
        if libraryIsEmpty {
          ContentUnavailableView("No media yet", systemImage: "photo.on.rectangle",
                                 description: Text("Upload, generate, or paste an image or video into your draft to reuse it here."))
        } else {
          ContentUnavailableView.search(text: search).frame(maxHeight: .infinity)
        }
      } else {
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 14)], spacing: 16) {
            ForEach(assets) { asset in
              if asset.kind.isVideoCompatible {
                DraftMediaTile(title: asset.title, url: asset.localURL(), video: true) {
                  insertVideo(asset)
                }
              } else {
                DraftMediaTile(title: asset.title, url: asset.localURL()) {
                  do { try load(asset.localURL(), fromLibrary: true) }
                  catch { failure = error.localizedDescription }
                }
              }
            }
            ForEach(extras.indices, id: \.self) { index in
              let image = extras[index]
              DraftMediaTile(title: image.title, data: image.data) {
                do { try insert(image) }
                catch { failure = error.localizedDescription }
              }
            }
          }
        }
      }
    }
    .padding(20)
    .onAppear {
      // Existing drafts and images synced from another Mac may predate this device's library.
      draftImages = draft.inlineImages.values.compactMap { data in
        let image = DraftLibraryImage(data: data, title: "Draft image")
        return image.existing(in: studio.mediaAssets) == nil ? image : nil
      }
    }
  }

  private func load(_ url: URL, fromLibrary: Bool) throws {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    if !fromLibrary, UTType(filenameExtension: url.pathExtension)?.conforms(to: .audiovisualContent) == true {
      let asset = try studio.keepVideo(DraftLibraryVideo(url: url, title: url.lastPathComponent), for: draft)
      insertVideo(asset)
      return
    }
    let image = DraftLibraryImage(data: try Data(contentsOf: url), title: url.lastPathComponent)
    try insert(image, fromLibrary: fromLibrary)
  }

  private func insert(_ image: DraftLibraryImage, fromLibrary: Bool = false) throws {
    guard let attachment = DraftEditorDocument.image(image.data, block: .body) else {
      failure = "Choose a readable image file."
      return
    }
    if !fromLibrary { try studio.keepImage(image, for: draft) }
    finish(attachment, message: "Image inserted")
  }

  private func insertVideo(_ asset: MediaAsset) {
    guard asset.fileExists() else { failure = "Video unavailable on this Mac."; return }
    finish(DraftEditorDocument.video(id: asset.id, asset: asset), message: "Video inserted")
  }

  private func finish(_ attachment: NSAttributedString, message: String) {
    guard controller.insert(attachment, for: request) else {
      dismiss()
      studio.showOverlay("Draft changed. Insert the saved item from Media.", symbol: "photo.on.rectangle", isError: true)
      return
    }
    dismiss()
    studio.saveDraft(draft, successMessage: message)
  }

  private var mediaLayout: DraftMediaLayout {
    if video { return .video }
    // Film Studio and Google accept aspect ratios. The other providers take pixel sizes.
    if imageEngine == .studioImage || (imageEngine == .flowcy && imageModel?.provider == "google") {
      return .image(aspectRatio: ratio)
    }
    let size = ImageSize(aspectRatio: ratio)
    return .image(size.dimensions(for: imageEngine == .model ? model?.modelID ?? "" : ""))
  }

  private func run() {
    guard canGenerate else { return }
    choices.video = video
    choices.save()
    let brief = prompt.trimmed
    let executor = studio.workflowEngine.executor
    let draftID = draft.id
    let designer = selectedDesigner
    var options = self.options
    if videoEngine == .template && length == .auto { options.timingModel = timingModel }
    let media: DraftMediaInputs?
    do {
      media = video && videoEngine != .template && choices.useDraftMedia
        ? try DraftMediaInputs(draft, context: studio.context, directory: ManagedMediaStore.defaultDirectory) : nil
    } catch { failure = error.localizedDescription; return }
    let submitted = studio.submitMedia(for: draft, request: request, controller: controller, prompt: brief, layout: mediaLayout) {
      [video, videoEngine, videoID, seconds, ratio, imageEngine, imageModel, flowcy, model, options, designer] _ in
      if video {
        let design: DraftLibraryVideo.Design = switch videoEngine {
        case .motion: .motion(designer)
        case .studioVideo: .filmModel(videoID)
        default: .template
        }
        let input = DraftLibraryVideo.input(prompt: brief, draftID: draftID, design: design, ratio: ratio, seconds: seconds, options: options)
        return .video(try await DraftLibraryVideo.generate(media?.applying(to: input) ?? input, executor: executor))
      }
      if imageEngine == .flowcy {
        guard let imageModel else { throw APIError.empty }
        return .image(try await flowcy.generate(prompt: brief, model: imageModel, ratio: ratio))
      }
      let selected = imageEngine == .codex ? ProviderStore.codexImageRef : imageEngine == .model ? model : nil
      return .image(try await DraftLibraryImage.generate(prompt: brief, draftID: draftID, model: selected,
                                                         ratio: ratio, executor: executor))
    }
    if submitted { dismiss() }
    else { failure = "The draft changed. Choose an insertion point again." }
  }
}

/// Shows each shape, so the choice reads without knowing the aspect ratio.
private struct DraftFormatPicker: View {
  @Binding var ratio: String
  let allowsSquare: Bool

  private var formats: [(name: String, ratio: String, size: CGSize)] {
    [("Landscape", "16:9", CGSize(width: 20, height: 11.5)), ("Square", "1:1", CGSize(width: 14, height: 14)),
     ("Portrait", "9:16", CGSize(width: 9, height: 16))].filter { allowsSquare || $0.1 != "1:1" }
  }

  var body: some View {
    HStack(spacing: 8) {
      ForEach(formats, id: \.ratio) { format in
        let selected = ratio == format.ratio
        let shape = RoundedRectangle(cornerRadius: 8)
        Button { ratio = format.ratio } label: {
          HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2).strokeBorder(lineWidth: 1.5)
              .frame(width: format.size.width, height: format.size.height)
            Text(format.name)
          }
          .foregroundStyle(selected ? Color.accentColor : Color.primary)
          .padding(.horizontal, 11).frame(height: 32)
          .background(selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08), in: shape)
          .overlay(shape.strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.2))
          .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help("\(format.name) · \(format.ratio)")
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
  }
}

private struct DraftMediaTile: View {
  let title: String
  var url: URL?
  var data: Data?
  var video = false
  let insert: () -> Void
  @State private var hovered = false
  @State private var thumbnail: CGImage?
  @State private var duration: Double?

  var body: some View {
    Button(action: insert) {
      VStack(alignment: .leading, spacing: 7) {
        Rectangle().fill(video ? Color.black : Color.secondary.opacity(0.09)).frame(height: 108)
          .overlay {
            if let thumbnail {
              Image(decorative: thumbnail, scale: 1).resizable().aspectRatio(contentMode: video ? .fit : .fill)
            } else { Image(systemName: video ? "film" : "photo").foregroundStyle(.secondary) }
          }
          .overlay(alignment: .bottom) {
            if video {
              HStack {
                Image(systemName: "play.fill").frame(width: 32, height: 32)
                  .background(.black.opacity(0.7), in: Circle())
                Spacer()
                if let duration, duration.isFinite, duration > 0 {
                  Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                }
              }
              .foregroundStyle(.white).padding(8)
            }
          }
          .clipShape(RoundedRectangle(cornerRadius: 9))
          .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(hovered ? Color.accentColor : .clear, lineWidth: 2))
        Text(title).lineLimit(1).truncationMode(.middle).font(.callout.weight(.medium))
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).help("Insert \(title)").onHover { hovered = $0 }
    .accessibilityLabel("Insert \(title)")
    .task(id: url) {
      if video, let url {
        let poster = await MediaVideoPoster.load(url)
        guard !Task.isCancelled else { return }
        thumbnail = poster?.image
        duration = poster?.duration
        return
      }
      thumbnail = await Task.detached(priority: .utility) { [url, data] () -> CGImage? in
        let source = url.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
          ?? data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
        guard let source else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
          kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 480
        ] as CFDictionary)
      }.value
    }
  }
}
