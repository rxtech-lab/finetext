import AVFoundation
import ImageIO
import MotionSwiftUI
import SwiftUI
import VideoEditorCore
import VideoEditorUI

/// Plays a film from its parts, before it is rendered: the animation runs live under its sound and cutaways.
/// New drafts replace the picture in place and keep the playhead.
struct FilmPreviewView: View {
  let film: FilmPreview
  var inline = false
  @State private var model = FilmPreviewModel()

  var body: some View {
    Group {
      if inline {
        SequenceViewerView(controller: model.transport, fps: film.fps, stage: AnyView(stage), showsScrubber: true)
          .onChange(of: model.transport.duration > 0 && !model.transport.isLoading, initial: true) {
            if model.transport.duration > 0 && !model.transport.isLoading { model.transport.play() }
          }
      } else {
        VSplitView {
          SequenceViewerView(controller: model.transport, fps: film.fps, stage: AnyView(stage))
            .frame(minHeight: 260, maxHeight: .infinity)
          FilmTimeline(model: model, seconds: film.seconds)
            // The toolbar, the ruler and a lane per track. More height would only be empty.
            .frame(minHeight: 120, maxHeight: 60 + 53 * CGFloat(max(1, model.timeline.tracks.count)))
        }
      }
    }
    .onChange(of: film, initial: true) { model.show(film) }
    .onDisappear { model.close() }
  }

  private var stage: some View {
    TimelineLayeredPreviewView(controller: model.preview) { playback in
      AnyView(AnimationSurface(playback: playback, model: model))
    }
    .overlay {
      if film.animation == nil {
        ContentUnavailableView("Animation on Its Way", systemImage: "film",
          description: Text("It plays here as soon as the agent writes its first draft."))
          .background(.black)
          .environment(\.colorScheme, .dark)
      }
    }
    .overlay(alignment: .bottomLeading) {
      if let problem = model.problem, film.animation != nil {
        Label(problem, systemImage: "exclamationmark.triangle.fill")
          .font(.caption)
          .lineLimit(3)
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .background(.regularMaterial, in: .rect(cornerRadius: 8))
          .padding(10)
      }
    }
  }
}

@MainActor @Observable private final class FilmPreviewModel {
  let transport: TimelinePlayerController
  let preview: TimelinePreviewController
  private(set) var timeline = Timeline(tracks: [])
  private(set) var media = FilmMediaResolver(files: [:])
  private(set) var player = MotionPlayer(configuration: .init(scale: 1, backend: .gpu, cacheBytes: 96 << 20))
  private(set) var project: [String: String]?
  /// Why the newest draft can't be shown. The last working picture stays on screen.
  var problem: String?
  @ObservationIgnored private var film: FilmPreview?
  @ObservationIgnored private var ids: [String: UUID] = [:]

  init() {
    transport = TimelinePlayerController()
    preview = TimelinePreviewController(transport: transport)
  }

  func show(_ film: FilmPreview) {
    guard film != self.film else { return }
    self.film = film
    project = film.project
    media = FilmMediaResolver(files: film.files)
    let used = FilmPreview.Lane.allCases.filter { lane in lane == .animation || film.clips.contains { $0.lane == lane } }
    let next = Timeline(id: id("timeline"), width: film.width, height: film.height, fps: film.fps, tracks: used.map { lane in
      Track(id: id("track \(lane)"), kind: lane == .cutaways || lane == .animation ? .video : .audio, name: lane.title,
            clips: film.clips.filter { $0.lane == lane }.enumerated().map { index, clip in
              let isImage = film.files[clip.source].map(FilmMediaResolver.isImage) == true
              let kind: SourceKind = lane == .animation ? .remotion : lane != .cutaways ? .audio : isImage ? .image : .video
              return Clip(id: id("\(clip.source) \(index)"),
                          source: ClipSource(id: clip.source, kind: kind, displayName: lane.title),
                          start: clip.start, duration: clip.duration, volume: clip.volume)
            })
    })
    guard next != timeline || film.animation != nil else { return }
    timeline = next
    preview.load(next, resolver: FilmPreviewResolver(film: film, media: media))
  }

  /// Keep a clip's identity across drafts, so the timeline and the live picture update in place.
  private func id(_ key: String) -> UUID {
    if let id = ids[key] { return id }
    let id = UUID()
    ids[key] = id
    return id
  }

  /// Compile off screen, then swap. A draft that doesn't run never replaces one that does.
  func compile(_ project: [String: String], for playback: LivePreviewPlayback) async {
    let next = MotionPlayer(configuration: player.configuration)
    next.loops = false
    next.isMuted = true
    await next.load(.files(project, entry: "src/index.tsx"), compositionID: "Main")
    guard !Task.isCancelled else { return }
    var failure: String?
    if case .failed(let message) = next.status { failure = message }
    if failure == nil, let composition = next.composition {
      let target = min(playback.command.frame, composition.durationInFrames - 1)
      next.seek(to: target)
      while next.displayedFrame?.frame != target, next.renderError == nil {
        do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
      }
      failure = next.renderError
    }
    if let failure {
      problem = "This draft can’t be previewed. " + (failure.split(separator: "\n").first.map(String.init) ?? "")
      // Let the sound play on. The label explains the missing or older picture.
      playback.received(type: "ready")
      return
    }
    player.pause()
    player = next
    problem = nil
    playback.received(type: "ready")
    follow(playback.command)
  }

  func follow(_ command: LivePreviewCommand) {
    guard let composition = player.composition else { return }
    let last = composition.durationInFrames - 1
    let frame = min(max(0, command.frame), last)
    if command.playing, frame < last {
      if !player.isPlaying {
        player.seek(to: frame)
        player.play()
      } else if abs(player.currentFrame - frame) > 3 {
        player.seek(to: frame)
      }
    } else {
      if player.isPlaying { player.pause() }
      if player.currentFrame != frame { player.seek(to: frame) }
    }
  }

  func close() {
    player.pause()
    transport.pause()
  }
}

private extension FilmPreview.Lane {
  var title: String {
    switch self {
    case .cutaways: "Cutaways"
    case .animation: "Animation"
    case .narration: "Narration"
    case .music: "Music"
    }
  }
}

/// The animation, drawn by MotionSwift and driven by the timeline's clock.
private struct AnimationSurface: View {
  let playback: LivePreviewPlayback
  let model: FilmPreviewModel

  var body: some View {
    ZStack {
      if let frame = model.player.displayedFrame {
        Image(decorative: frame.image, scale: 1).resizable().interpolation(.high)
      }
    }
    .task(id: model.project) {
      if let project = model.project { await model.compile(project, for: playback) }
    }
    .modifier(PreviewScale(player: model.player, size: model.timeline.size))
    .onChange(of: playback.command) { model.follow(playback.command) }
  }
}

/// Applies the resolution chosen in the viewer's tools menu.
private struct PreviewScale: ViewModifier {
  @AppStorage(PreviewResolution.storageKey) private var resolution = PreviewResolution.standard
  let player: MotionPlayer
  let size: CGSize

  func body(content: Content) -> some View {
    let scale = resolution.scale(width: Int(size.width), height: Int(size.height))
    content.onChange(of: scale, initial: true) {
      var configuration = player.configuration
      configuration.scale = scale
      player.update(configuration: configuration)
    }
  }
}

/// The film's tracks. FineText writes this timeline from the agent's work, so it is view only.
private struct FilmTimeline: View {
  let model: FilmPreviewModel
  let seconds: Int
  @State private var zoom = 10.0
  @State private var selection: Set<UUID> = []
  @State private var width: CGFloat = 0
  /// The zoom that shows the whole film. Following it stops once the reader picks another.
  @State private var fitted = 10.0

  var body: some View {
    let transport = model.transport
    SequenceTimelineView(
      timeline: .constant(model.timeline),
      playhead: Binding(get: { transport.currentTime }, set: { transport.seek(to: $0) }),
      selectedClipIDs: $selection,
      pixelsPerSecond: $zoom,
      isPlaying: transport.isPlaying,
      isEditable: false,
      resolver: model.media
    )
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { value in
      width = value
      fit()
    }
    .onChange(of: seconds) { fit() }
  }

  /// Show the whole film beside the track names.
  private func fit() {
    guard width > 200 else { return }
    let following = zoom == fitted
    fitted = max(0.5, Double(width - 150) / Double(max(1, seconds)))
    if following { zoom = fitted }
  }
}

private struct FilmMediaResolver: MediaResolver {
  let files: [String: URL]

  static func isImage(_ url: URL) -> Bool {
    ["png", "jpg", "jpeg", "heic", "webp", "gif", "tiff"].contains(url.pathExtension.lowercased())
  }

  func resolve(_ source: ClipSource) async throws -> ResolvedMedia {
    guard let url = files[source.id], FileManager.default.isReadableFile(atPath: url.path) else {
      throw MediaResolverError.missing(source)
    }
    if Self.isImage(url) {
      guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
            let info = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
            let width = info[kCGImagePropertyPixelWidth] as? Double, let height = info[kCGImagePropertyPixelHeight] as? Double else {
        throw MediaResolverError.missing(source)
      }
      return .file(url, naturalDuration: nil, naturalSize: CGSize(width: width, height: height))
    }
    return .file(url, naturalDuration: try await AVURLAsset(url: url).load(.duration).seconds, naturalSize: nil)
  }

  func thumbnail(for source: ClipSource, at time: TimeInterval) async -> CGImage? {
    guard let url = files[source.id] else { return nil }
    if Self.isImage(url) {
      let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 240]
      return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
    }
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 240, height: 240)
    return try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
  }
}

@MainActor private final class FilmPreviewResolver: TimelinePreviewResolver {
  private let film: FilmPreview
  private let media: FilmMediaResolver

  init(film: FilmPreview, media: FilmMediaResolver) {
    self.film = film
    self.media = media
  }

  func preview(_ source: ClipSource) async throws -> TimelinePreviewSource {
    guard source.id == FilmPreview.animationSource else { return .media(try await media.resolve(source)) }
    return .live(LivePreviewDescriptor(url: URL(filePath: "/animation"), fps: film.fps, frames: film.seconds * film.fps,
                                       width: film.width, height: film.height))
  }

  func renderedPreview(_ source: ClipSource, progress: @escaping @MainActor (String) -> Void) async throws -> ResolvedMedia {
    throw MediaResolverError.unrendered(source)
  }

  func release() {}
}
