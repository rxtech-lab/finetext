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
  @State private var ratio = "16:9"
  @State private var video: Bool
  @State private var model: ModelRef?
  @State private var imageEngine: Engine = .flowcy
  @State private var videoEngine: Engine
  @State private var imageModels: [FlowcyImages.Model] = []
  @State private var videoModels: [FilmGenerationModel] = []
  @State private var imageID = ""
  @State private var videoID = ""
  private enum Length: Hashable { case auto, preset(Int), custom }
  @State private var motionLength = Length.auto
  @State private var templateLength = Length.preset(8)
  @State private var customLength = "2:00"
  @State private var modelSeconds = 8
  @State private var useDraftMedia = true
  @State private var designModel: ModelRef?
  @State private var options = DraftVideoOptions(narration: true, music: true)
  private var selectedDesigner: ModelRef? { designModel ?? studio.workspace.preferences.lastModel(.rewrite) }
  private var needsSound: Bool { options.narration || options.music }
  @State private var catalogError: String?
  @State private var refresh = 0
  @State private var signingIn = false

  private enum Engine: String {
    case flowcy = "Flowcy"
    case codex = "Codex"
    case model = "Other image model"
    case studioImage = "Film Studio"
    case studioVideo = "Film Studio video model"
    case motion = "Motion Video"
    case template = "Film Studio template"
  }

  private var engine: Engine { video ? videoEngine : imageEngine }
  private var installed: Bool { FilmStudioInstallation.shared.installed }
  private var flowcy: FlowcyImages {
    FlowcyImages { [account = providers.flowcy] refresh in try await account.accessToken(forceRefresh: refresh) }
  }
  private var imageModel: FlowcyImages.Model? { imageModels.first { $0.id == imageID } }
  private var videoModel: FilmGenerationModel? { videoModels.first { $0.id == videoID } }
  private var modelDurations: [Int] { FilmGenerationModel.durations(for: videoID) }
  private var length: Length {
    switch videoEngine {
    case .motion: motionLength
    case .template: templateLength
    default: .preset(modelSeconds)
    }
  }
  private var seconds: Int? {
    switch length {
    case .auto: nil
    case .preset(let value): value
    case .custom: VideoLength.parse(customLength)
    }
  }
  private var timingModel: ModelRef? {
    options.timingModel ?? studio.workspace.preferences.lastModel(.rewrite)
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
      return installed && providers.flowcy.isSignedIn && videoModel != nil && catalogError == nil && modelDurations.contains(modelSeconds)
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
    _source = State(initialValue: request.source)
    _video = State(initialValue: request.video)
    _videoEngine = State(initialValue: request.motion ? .motion : .studioVideo)
    _prompt = State(initialValue: request.prompt)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Add Media").font(.title3.bold())
        if source != .library {
          Picker("Media type", selection: $video) {
            Text("Image").tag(false)
            Text("Video").tag(true)
          }
          .labelsHidden().pickerStyle(.segmented).frame(width: 165)
        }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(20)
      Picker("Media source", selection: $source) {
        ForEach(DraftMediaRequest.Source.allCases, id: \.self) { tab in
          Text(tab.rawValue).tag(tab)
        }
      }
      .labelsHidden().pickerStyle(.segmented)
      .frame(width: 360).padding(.bottom, 18)
      Divider()
      Group {
        switch source {
        case .upload: upload
        case .generate: generate
        case .library: library
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(minWidth: 560, idealWidth: 620, maxWidth: .infinity, minHeight: 510, idealHeight: 660, maxHeight: .infinity)
    .onAppear {
      if let last = studio.workspace.preferences.lastModel(.image), providers.isAvailable(last) {
        if providers.isCodex(last) { imageEngine = .codex }
        else if !providers.isFlowcy(last) { imageEngine = .model; model = last }
      } else if providers.codex != nil { imageEngine = .codex }
      FilmStudioInstallation.shared.refresh()
    }
    .sheet(isPresented: $signingIn) { FlowcySignInSheet { refresh += 1 } }
    .onChange(of: engine) { adjustFormat() }
    .onChange(of: videoID) { adjustFormat() }
    .fileImporter(isPresented: $pickingFile, allowedContentTypes: video ? [.movie] : [.image]) { result in
      do { try load(result.get(), fromLibrary: false) }
      catch { failure = error.localizedDescription }
    }
    .alert("Couldn’t insert media", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(failure ?? "") }
  }

  private var upload: some View {
    VStack(spacing: 14) {
      Image(systemName: video ? "video.badge.plus" : "photo.badge.plus").font(.system(size: 38, weight: .light)).foregroundStyle(.tint)
      Text(video ? "Drop a video here" : "Drop an image here").font(.headline)
      Text("FineText saves a copy in your Media Library.").foregroundStyle(.secondary)
      Button(video ? "Choose Video…" : "Choose Image…") { pickingFile = true }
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
    .padding(24)
  }

  private func adjustFormat() {
    if !modelDurations.contains(modelSeconds) { modelSeconds = 8 }
    if engine == .studioVideo, ratio == "1:1" { ratio = "16:9" }
  }

  private var generate: some View {
    VStack(alignment: .leading, spacing: 14) {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Label(request.prompt.isEmpty ? (video ? "Describe the video" : "Describe the image") : "Illustrate your selection",
                systemImage: "sparkles").font(.headline)
          TextEditor(text: $prompt)
            .font(.body).scrollContentBackground(.hidden).padding(8)
            .frame(minHeight: 104, idealHeight: 140, maxHeight: 210)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .focused($editingPrompt)
            .accessibilityLabel(video ? "Video prompt" : "Image prompt")
          Picker("Create with", selection: video ? $videoEngine : $imageEngine) {
            ForEach(video ? [Engine.studioVideo, .motion, .template] : [.flowcy, .codex, .studioImage, .model], id: \.self) {
              Text($0.rawValue).tag($0)
            }
          }
          modelOptions
          HStack {
            Picker("Format", selection: $ratio) {
              Text("Landscape").tag("16:9")
              if engine != .studioVideo { Text("Square").tag("1:1") }
              Text("Portrait").tag("9:16")
            }.pickerStyle(.segmented)
            if engine == .studioVideo {
              Picker("Duration", selection: $modelSeconds) {
                ForEach(modelDurations, id: \.self) { Text("\($0)s").tag($0) }
              }.frame(width: 135)
            } else if video {
              Picker("Duration", selection: engine == .motion ? $motionLength : $templateLength) {
                Text(VideoLength.auto.title).tag(Length.auto)
                ForEach([8, 15, 30, 60, 90], id: \.self) { Text("\($0)s").tag(Length.preset($0)) }
                Text(VideoLength.custom.title).tag(Length.custom)
              }.fixedSize()
            }
          }
          if video {
            durationDetails
            TextField("Style prompt (optional)", text: $options.style, axis: .vertical)
              .textFieldStyle(.roundedBorder).lineLimit(2...4)
            if engine != .template {
              DestinationLanguagePicker(code: $options.language)
              if draft.originalText.contains("][finetext-") {
                Toggle("Reference draft media", isOn: $useDraftMedia)
                  .help("Use media titles and nearby text as context. Motion videos can also include compatible Film Studio takes.")
              }
            }
          }
          if engine == .motion {
            HStack {
              Toggle("Narration", isOn: $options.narration)
              Toggle("Music", isOn: $options.music)
            }.toggleStyle(.checkbox)
            if needsSound && !providers.flowcy.isSignedIn {
              Button("Sign In to Flowcy…") { signingIn = true }.disabled(!providers.flowcy.isConfigured)
            } else {
              if options.narration { SpeechProviderPicker(selection: $options.speechProvider) }
              if options.music { FilmModelPicker(capability: .music, selection: $options.musicModel) }
            }
          }
        }
        .padding(3)
      }
      Divider()
      HStack(spacing: 18) {
        Text(generationNote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button("Generate & Insert", systemImage: "sparkles", action: run)
          .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
          .disabled(!canGenerate)
      }
    }
    .padding(22)
    .onAppear { editingPrompt = true }
    .task(id: "\(engine.rawValue)-\(installed)-\(providers.flowcy.isSignedIn)-\(refresh)") { await loadCatalog() }
  }

  @ViewBuilder private var durationDetails: some View {
    if length == .auto {
      if engine == .template {
        StepModelPicker(kind: .text, purpose: .rewrite, selected: options.timingModel, inline: true,
                        label: "Timing model", defaultTitle: "Last rewrite model") { options.timingModel = $0 }
        if timingModel.map(providers.isAvailable) != true {
          Text("Choose an available timing model.").foregroundStyle(.secondary)
        }
      }
      Text("Auto chooses a length that fits your text and any narration.")
        .font(.callout).foregroundStyle(.secondary)
    } else if length == .custom {
      HStack {
        TextField("Custom length", text: $customLength)
          .textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 200)
        Text("Enter seconds, m:ss or h:mm:ss.")
          .font(.callout).foregroundStyle(seconds == nil ? Color.red : Color.secondary)
      }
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
      StepModelPicker(kind: .text, purpose: .rewrite, selected: designModel, inline: true,
                      label: "Design model", defaultTitle: "Last rewrite model") { designModel = $0 }
      if selectedDesigner.map(providers.isAvailable) != true {
        Text("Choose an available design model.").foregroundStyle(.secondary)
      }
    } else if engine == .codex && providers.codex == nil {
      Label("Codex is unavailable. Install and sign in to the Codex CLI.", systemImage: "exclamationmark.triangle")
        .foregroundStyle(.secondary)
    } else if engine == .model {
      StepModelPicker(kind: .image, purpose: .image, selected: model, inline: true,
                      label: "Image model", defaultTitle: "Choose model") { model = $0 }
    } else if engine == .flowcy || engine == .studioVideo || engine == .studioImage {
      if !providers.flowcy.isSignedIn {
        Button("Sign In to Flowcy…") { signingIn = true }.disabled(!providers.flowcy.isConfigured)
      } else if engine == .flowcy || (engine == .studioVideo && installed) {
        HStack {
          if let catalogError {
            Text(catalogError).font(.callout).foregroundStyle(.secondary).lineLimit(2)
          } else if engine == .flowcy, !imageModels.isEmpty {
            Picker("Image model", selection: $imageID) {
              ForEach(imageModels) { Text($0.displayName).tag($0.id) }
            }
          } else if engine == .studioVideo, !videoModels.isEmpty {
            Picker("Video model", selection: $videoID) {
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
        if imageModel == nil { imageID = (models.first { $0.isDefault == true } ?? models.first)?.id ?? "" }
        if models.isEmpty { catalogError = "No Flowcy image models available." }
      } else if engine == .studioVideo, installed {
        let models = try await studio.filmStudio.videoModels(refresh: refresh > 0)
        try Task.checkCancellation()
        videoModels = models
        if videoModel == nil { videoID = (models.first { $0.isDefault == true } ?? models.first)?.id ?? "" }
      }
    } catch {
      if !Task.isCancelled { catalogError = error.localizedDescription }
    }
  }

  private var library: some View {
    let assets = studio.mediaAssets.filter {
      ($0.kind == .image || $0.kind.isVideoCompatible) && (search.trimmed.isEmpty || $0.title.localizedStandardContains(search.trimmed))
    }
    let extras = draftImages.filter { search.trimmed.isEmpty || $0.title.localizedStandardContains(search.trimmed) }
    return VStack(spacing: 14) {
      HStack {
        TextField("Search images and videos", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
        Spacer()
        Text("Click to insert at the cursor").font(.callout).foregroundStyle(.secondary)
      }
      if assets.isEmpty && extras.isEmpty {
        if search.trimmed.isEmpty {
          ContentUnavailableView("No media yet", systemImage: "photo.on.rectangle",
                                 description: Text("Upload, generate, or paste an image or video into your draft to reuse it here."))
        } else {
          ContentUnavailableView.search(text: search)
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
    if !fromLibrary && video {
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

  private func run() {
    guard canGenerate else { return }
    let brief = prompt.trimmed
    let executor = studio.workflowEngine.executor
    let draftID = draft.id
    let designer = selectedDesigner
    var options = self.options
    if videoEngine == .template && length == .auto { options.timingModel = timingModel }
    let media: DraftMediaInputs?
    do {
      media = video && videoEngine != .template && useDraftMedia
        ? try DraftMediaInputs(draft, context: studio.context, directory: ManagedMediaStore.defaultDirectory) : nil
    } catch { failure = error.localizedDescription; return }
    let submitted = studio.submitMedia(for: draft, request: request, controller: controller, prompt: brief, video: video) {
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
