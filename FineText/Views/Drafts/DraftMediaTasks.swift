import AppKit
import SwiftUI

enum DraftMediaOutput {
  case image(DraftLibraryImage)
  case video(DraftLibraryVideo)
}

extension StudioController {
  /// The sheet supplies immutable settings. Only the workspace owns the task.
  func submitMedia(for draft: ContentDraft, request: DraftMediaRequest, controller: RichDraftEditorController,
                   prompt: String, layout: DraftMediaLayout,
                   generate: @escaping @MainActor (DraftMediaJob) async throws -> DraftMediaOutput) -> Bool {
    guard let editor = controller.textView, request.revision == controller.revision else { return false }
    let job = DraftMediaJob(draftID: draft.id, editor: editor, request: request, prompt: prompt, layout: layout)
    draftMediaJobs.append(job)
    if job.video { GenerationNotifier.shared.prepare() }
    job.start { [self] job in
      defer { draftMediaJobs.removeAll { $0.id == job.id } }
      do {
        try Task.checkCancellation()
        let result = try await generate(job)
        try Task.checkCancellation()
        guard drafts.contains(where: { $0.id == job.draftID }) else { return }
        job.saving = true
        let attachment: NSAttributedString
        switch result {
        case .image(let image):
          guard let content = DraftEditorDocument.image(image.data, block: .body) else { throw CocoaError(.fileReadCorruptFile) }
          if case .image(let data) = request.target {
            try keepImage(DraftLibraryImage(data: data, title: "Original image"), for: draft)
          }
          try keepImage(image, for: draft)
          attachment = content
        case .video(let video):
          let asset = try keepVideo(video, for: draft)
          attachment = DraftEditorDocument.video(id: asset.id, asset: asset)
        }
        if job.video { GenerationNotifier.shared.send(.init(.video, id: job.id, draftID: draft.id, name: job.prompt)) }
        guard applyMedia(attachment, job: job, draft: draft) else {
          showOverlay("Draft changed. Insert the saved item from Media.", symbol: "photo.on.rectangle")
          return
        }
        let media = job.video ? "Video" : "Image"
        saveDraft(draft, successMessage: media + (request.target == nil ? " inserted" : " refined"))
      } catch {
        if !Task.isCancelled {
          if job.video {
            GenerationNotifier.shared.send(.init(.video, id: job.id, draftID: job.draftID, name: job.prompt, error: error))
          }
          showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
        }
      }
    }
    return true
  }

  private func applyMedia(_ attachment: NSAttributedString, job: DraftMediaJob, draft: ContentDraft) -> Bool {
    if let view = job.anchor.editor, view.window != nil {
      guard let storage = view.textStorage, DraftEditorDocument(storage).markdown == draft.originalText else { return false }
      return job.anchor.apply(attachment, in: view)
    }
    // The user moved to another draft. Apply the same TextKit operation to
    // the original only if it still matches the document we were tracking.
    let view = RichDraftTextView(frame: .zero)
    let original = DraftEditorDocument(markdown: draft.originalText, images: draft.inlineImages)
    guard let storage = view.textStorage else { return false }
    storage.setAttributedString(original.render())
    guard DraftEditorDocument(storage).markdown == original.markdown else { return false }
    for pending in draftMediaJobs where pending.draftID == draft.id { pending.anchor.attach(view) }
    guard job.anchor.apply(attachment, in: view) else { return false }
    let updated = DraftEditorDocument(storage)
    draft.originalText = updated.markdown
    draft.replaceInlineImages(updated.images)
    return true
  }
}

/// Keep the pending media visible even when the writer scrolls away from its insertion point.
struct DraftMediaProgress: View {
  let jobs: [DraftMediaJob]

  @State private var selected: UUID?

  var body: some View {
    HStack {
      if let job = jobs.first(where: { $0.id == selected }) ?? jobs.last {
        DraftMediaCard(job: job)
        if jobs.count > 1 {
          Menu("\(jobs.count) jobs") {
            ForEach(jobs) { option in
              Button(String(option.prompt.prefix(50))) { selected = option.id }
            }
          }
          .fixedSize()
        }
      }
    }
    .onChange(of: jobs.map(\.id), initial: true) { previous, current in
      if let latest = current.last, !previous.contains(latest) { selected = latest }
    }
  }
}

struct DraftVideoPlayer: View {
  let source: DraftVideoSource
  let close: () -> Void
  private let motion: LiveMotion?
  @State private var showsTimeline = false

  init(source: DraftVideoSource, close: @escaping () -> Void) {
    self.source = source
    self.close = close
    motion = if case .saved(let url, _) = source { LiveMotion(contentsOf: url) } else { nil }
  }

  /// Nil for a movie file, which has no separate tracks to show.
  private var film: FilmPreview? {
    if case .live(let job) = source { job.preview } else { motion?.film }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "film").foregroundStyle(.tint).accessibilityHidden(true)
        Text(source.title).font(.headline).lineLimit(1).help(source.title)
        Spacer()
        if film != nil {
          Button("Open timeline", systemImage: "slider.horizontal.below.rectangle") { showsTimeline = true }
            .buttonStyle(.plain).labelStyle(.iconOnly).font(.title3)
            .foregroundStyle(.secondary).help("Open timeline")
        }
        Button("Close video", systemImage: "xmark.circle.fill", action: close)
          .buttonStyle(.plain).labelStyle(.iconOnly).font(.title3)
          .foregroundStyle(.secondary).help("Close video")
      }
      .padding(.horizontal, 4)
      .frame(height: DraftVideoCard.header)
      player
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .clipShape(.rect(cornerRadius: DraftVideoCard.mediaRadius))
        .environment(\.colorScheme, .dark)
    }
    .padding([.horizontal, .bottom], DraftVideoCard.inset)
    .draftMediaCard()
    .sheet(isPresented: $showsTimeline) {
      // Read the film here, so a video that is still being made keeps updating.
      if let film { DraftTimelineSheet(title: source.title, film: film) }
    }
  }

  @ViewBuilder private var player: some View {
    if let film {
      FilmPreviewView(film: film, inline: true, poster: motion?.poster, paused: showsTimeline)
    } else if case .saved(let url, _) = source {
      VideoPlayback(url: url)
    }
  }
}

/// Frame-by-frame controls and every track, away from the draft.
private struct DraftTimelineSheet: View {
  @Environment(\.dismiss) private var dismiss
  let title: String
  let film: FilmPreview

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(title).font(.headline).lineLimit(1)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding()
      Divider()
      FilmPreviewView(film: film).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(minWidth: 720, idealWidth: 960, maxWidth: .infinity, minHeight: 520, idealHeight: 680, maxHeight: .infinity)
  }
}

private struct DraftMediaCard: View {
  let job: DraftMediaJob

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: job.video ? "film" : "photo")
        .font(.title).foregroundStyle(.tint)
        .frame(width: 66, height: 56)
        .background(.tint.opacity(0.09), in: .rect(cornerRadius: 8))
      VStack(alignment: .leading, spacing: 5) {
        TimelineView(.periodic(from: job.started, by: 1)) { tick in
          let percent = job.progress(at: tick.date)
          HStack {
            Text(job.title).font(.headline)
            Spacer()
            Text(job.measured == nil ? "Est. \(percent)%" : "\(percent)%")
              .monospacedDigit().foregroundStyle(.secondary)
          }
          ProgressView(value: Double(percent), total: 100).progressViewStyle(.linear)
            .accessibilityLabel(job.title)
        }
        Text(job.prompt).lineLimit(1).font(.caption).foregroundStyle(.secondary)
      }
      if job.preview != nil {
        Button("Preview", systemImage: "play.fill") { job.anchor.editor?.playPreview(job) }
      }
      Button("Cancel", systemImage: "xmark.circle.fill") {
        job.task?.cancel()
      }
        .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary).help("Cancel generation")
    }
    .padding(12)
    .background(.regularMaterial, in: .rect(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
  }
}

extension StudioController {
  /// Stage a fresh item so an invalid reply, cancellation, or later edit
  /// can't change a previous version in Media or an existing post.
  func refineMotion(_ asset: MediaAsset, instructions: String, model: ModelRef) async throws -> DraftLibraryVideo {
    guard let filmID = asset.filmStudioDocumentID, let source = asset.filmStudioAssetID else {
      throw FilmStudioError.toolError("This video has no editable Film Studio project.")
    }
    let video = FilmStudioClip(kind: .video, filmID: filmID, sourceID: source, duration: asset.durationSeconds)
    let original = try await filmStudio.composition(video)
    let saved = LiveMotion(contentsOf: asset.localURL())
    let ids = saved?.assetIDs ?? runs.first(where: { $0.id == asset.runID })?.stepResults
      .first(where: { $0.outputMediaAssetIDs.last == asset.id })?.outputMediaAssetIDs ?? []
    let parts = ids.compactMap { id in mediaAssets.first { $0.id == id && $0.filmStudioDocumentID == filmID } }
    let clips = parts.compactMap { part -> FilmStudioClip? in
      guard let source = part.filmStudioAssetID else { return nil }
      var clip = FilmStudioClip(kind: part.kind, filmID: filmID, sourceID: source, duration: part.durationSeconds)
      clip.fileURL = part.localURL()
      clip.parts = part.trackParts(among: mediaAssets)
      clip.assetIDs = [part.id]
      return clip
    }
    let visuals = clips.filter(\.isCutaway)
    let audio = [MediaAssetKind.narration, .music].compactMap { kind in clips.last { $0.kind == kind } }
    let reply = try await Self.runTextGeneration(workspace: workspace, prompt: original.editPrompt(instructions), modelRef: model)
    try Task.checkCancellation()
    let composition = try original.refined(with: reply.text, instructions: instructions, visuals: visuals)
    let sourceCode = try composition.source()
    var preview = saved?.film ?? FilmPreview(composition, animation: sourceCode, audio: audio, visuals: visuals)
    preview.animation = sourceCode
    await AgentActivity.show(preview)
    let staged = try await filmStudio.stage(composition, filmID: filmID, audio: audio)
    try await filmStudio.checkComposition(staged)
    try Task.checkCancellation()
    let frames = try? await filmStudio.frames(of: staged, fps: composition.fps, count: 3)
    let poster = (frames?.first?.image).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [:]) }
    let live = LiveMotion(film: preview, poster: poster, assetIDs: ids.filter { $0 != asset.id })
    let payload = GeneratedMediaPayload(kind: .video, title: String(instructions.prefix(64)), sourceURL: nil,
      rawData: try JSONEncoder().encode(live), fileExtension: MediaAsset.liveMotionExtension, mimeType: "application/vnd.finetext.motion+json",
      source: .filmStudio, durationSeconds: Double(composition.seconds), filmStudioDocumentID: staged.filmID,
      filmStudioAssetID: staged.sourceID, width: composition.width, height: composition.height)
    return DraftLibraryVideo(url: nil, title: payload.title, generated: payload)
  }
}
