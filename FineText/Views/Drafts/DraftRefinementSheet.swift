import AVFoundation
import SwiftUI

struct DraftRefinementSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(ProviderStore.self) private var providers
  @Environment(\.dismiss) private var dismiss
  let draft: ContentDraft
  let request: DraftMediaRequest
  let controller: RichDraftEditorController
  let target: DraftMediaTarget
  @State private var prompt = ""
  @State private var model: ModelRef?
  @State private var ratio = "16:9"
  @State private var poster: NSImage?
  @State private var duration = 0.0
  @State private var trim = DraftMovieEdit()
  @State private var error: String?
  @FocusState private var editing: Bool

  private var asset: MediaAsset? {
    guard case .video(let id) = target else { return nil }
    return studio.mediaAssets.first { $0.id == id }
  }

  private var motion: Bool { asset?.isLiveMotion == true || asset?.filmStudioAssetID?.hasPrefix("remotion:") == true }
  private var movie: Bool { target.isVideo && !motion }

  private var canSubmit: Bool {
    if movie { return duration > 0 && trim.valid(duration: duration) }
    guard !prompt.trimmed.isEmpty, let model, providers.isAvailable(model) else { return false }
    if motion { return FilmStudioInstallation.shared.installed }
    return !providers.isFlowcy(model)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(target.isVideo ? "Refine Video" : "Refine Image").font(.title3.bold())
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if let poster {
        Image(nsImage: poster).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 155)
          .accessibilityLabel("Current version")
      }
      if movie {
        movieControls
      } else {
        Text("What would you like to change?").font(.headline)
        TextEditor(text: $prompt)
          .scrollContentBackground(.hidden).padding(8)
          .frame(minHeight: 85, maxHeight: .infinity)
          .background(.background, in: .rect(cornerRadius: 8))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
          .focused($editing).accessibilityLabel("Refinement instructions")
        StepModelPicker(kind: motion ? .text : .image, purpose: motion ? .rewrite : .image,
                        selected: model, inline: true, defaultTitle: "Choose model", showsStepDefault: false) { model = $0 }
        if motion {
          FilmStudioInstallButton()
          Text("Edits the animation and keeps its timing and sound.").foregroundStyle(.secondary)
        } else {
          Picker("Format", selection: $ratio) {
            Text("Landscape").tag("16:9")
            Text("Square").tag("1:1")
            Text("Portrait").tag("9:16")
          }.pickerStyle(.segmented)
          Text("Choose Codex or a provider with image editing. The selected model receives this image and your instructions.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      Divider()
      HStack {
        Text("The original stays in Media.").foregroundStyle(.secondary)
        Spacer()
        Button("Refine & Replace", systemImage: "wand.and.stars", action: submit)
          .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
          .disabled(!canSubmit)
      }
    }
    .padding(22)
    .frame(minWidth: 520, idealWidth: 580, maxWidth: .infinity, minHeight: 500, idealHeight: 560, maxHeight: .infinity)
    .task { await prepare() }
    .alert("Couldn’t refine media", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(error ?? "") }
  }

  private var movieControls: some View {
    Form {
      if duration > 0 {
        Text("Trim this clip on this Mac.").foregroundStyle(.secondary)
        LabeledContent("Start") {
          Slider(value: $trim.start, in: 0...duration)
          Text(trim.start, format: .number.precision(.fractionLength(2))).monospacedDigit()
        }
        LabeledContent("End") {
          Slider(value: $trim.end, in: 0...duration)
          Text(trim.end, format: .number.precision(.fractionLength(2))).monospacedDigit()
        }
        Picker("Speed", selection: $trim.speed) {
          ForEach([0.5, 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in Text("\(rate.formatted())×").tag(rate) }
        }
        Toggle("Mute audio", isOn: $trim.muted)
      } else { Text("No playable video loaded.").foregroundStyle(.secondary) }
    }.formStyle(.grouped)
  }

  private func prepare() async {
    editing = true
    let last = studio.workspace.preferences.lastModel(motion ? .rewrite : .image)
    if let last, providers.isAvailable(last), motion || !providers.isFlowcy(last) { model = last }
    else if providers.codex != nil { model = motion ? ProviderStore.codexTextRef : ProviderStore.codexImageRef }
    switch target {
    case .image(let data):
      poster = NSImage(data: data)
      if let size = poster?.size { ratio = size.width == size.height ? "1:1" : size.width > size.height ? "16:9" : "9:16" }
    case .video:
      guard let asset, asset.fileExists() else { error = "Video unavailable on this Mac."; return }
      FilmStudioInstallation.shared.refresh()
      let url = asset.localURL()
      if let frame = await MediaVideoPoster.load(url)?.image {
        poster = NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
      }
      if movie, let time = try? await AVURLAsset(url: url).load(.duration).seconds, time.isFinite, time > 0 {
        duration = time
        trim.end = time
      }
    }
  }

  private func submit() {
    guard canSubmit else { return }
    let instructions = movie ? "Editing \(asset?.title ?? "video")" : prompt.trimmed
    let submitted = studio.submitMedia(for: draft, request: request, controller: controller,
                                       prompt: instructions, layout: target.isVideo ? .video : .image(aspectRatio: ratio)) {
      [target, studio, asset, model, ratio, motion, trim] job in
      switch target {
      case .image(let data):
        guard let model, let result = try await StudioController.runImageGeneration(
          workspace: studio.workspace, prompt: instructions, aspectRatio: ratio, modelRef: model, input: data)
        else { throw APIError.empty }
        return .image(DraftLibraryImage(data: result, title: String(instructions.prefix(64)), source: .fineTextImage))
      case .video:
        guard let asset, asset.fileExists() else { throw CocoaError(.fileNoSuchFile) }
        if motion, let model {
          return .video(try await studio.refineMotion(asset, instructions: instructions, model: model))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "\(job.id).mov")
        job.temporaryFile = url
        try await trim.export(asset.localURL(), to: url) { job.measured = $0 }
        return .video(DraftLibraryVideo(url: url, title: asset.title + " · Edit"))
      }
    }
    if submitted { dismiss() }
    else { error = "The draft changed. Select the item again." }
  }
}
