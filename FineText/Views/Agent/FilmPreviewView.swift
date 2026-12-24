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
  /// A simple player for a draft, without the editing viewer and its timeline.
  var inline = false
  /// A still to show until the animation is ready.
  var poster: Data?
  /// An inline player pauses while something covers it.
  var paused = false
  @State private var model = FilmPreviewModel()

  var body: some View {
    Group {
      if inline {
        InlineFilmPlayer(model: model, poster: poster, fps: film.fps, hasSound: film.clips.contains { $0.lane != .animation }) { stage }
          .onChange(of: model.transport.duration > 0 && !model.transport.isLoading, initial: true) {
            // Every new draft loads again. Start only once, so a later draft never undoes a pause.
            guard !model.started, model.transport.duration > 0, !model.transport.isLoading else { return }
            model.started = true
            if !paused { model.transport.play() }
          }
          .onChange(of: paused) { if paused { model.transport.pause() } }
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
  /// False until the first draft has compiled or failed.
  private(set) var settled = false
  /// Why the newest draft can't be shown. The last working picture stays on screen.
  var problem: String?
  /// True once an inline player has started by itself.
  @ObservationIgnored var started = false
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
      settled = true
      // Let the sound play on. The label explains the missing or older picture.
      playback.received(type: "ready")
      return
    }
    player.pause()
    player = next
    problem = nil
    settled = true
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

/// Plays like the system video player: click the picture to play or pause, and move the pointer to show the controls.
private struct InlineFilmPlayer<Stage: View>: View {
  let model: FilmPreviewModel
  let poster: Data?
  let fps: Int
  let hasSound: Bool
  @ViewBuilder let stage: Stage

  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var awake = false
  @State private var movements = 0
  @State private var scrubbing = false

  private var transport: TimelinePlayerController { model.transport }
  private var failed: Bool { model.preview.lastError != nil || transport.lastError != nil }
  /// The timeline has no picture at its very end, so stop just inside the last frame.
  /// It's close enough to the end that Play starts over.
  private var end: Double { max(0, transport.duration - 0.25 / Double(max(1, fps))) }
  private var showsControls: Bool { awake || scrubbing || voiceOver || !transport.isPlaying }

  var body: some View {
    stage
      .overlay {
        if !model.settled && !failed {
          Color.black
            .overlay {
              if let poster, let image = NSImage(data: poster) { Image(nsImage: image).resizable().scaledToFit() }
            }
            .overlay { ProgressView().controlSize(.regular).accessibilityLabel("Loading video") }
        }
      }
      .overlay {
        if let error = transport.lastError {
          Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).lineLimit(3)
            .padding(10).background(.regularMaterial, in: .rect(cornerRadius: 8)).padding()
        }
      }
      .contentShape(Rectangle())
      .onTapGesture { transport.togglePlay() }
      .overlay(alignment: .bottom) {
        InlineFilmControls(transport: transport, end: end, hasSound: hasSound, scrubbing: $scrubbing)
          .padding(10)
          .opacity(showsControls && model.settled ? 1 : 0)
          .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsControls)
      }
      .onChange(of: transport.isPlaying) {
        if !transport.isPlaying && transport.currentTime > end { transport.seek(to: end) }
      }
      .onContinuousHover { phase in
        if case .active = phase { awake = true; movements += 1 } else { awake = false }
      }
      .task(id: movements) {
        do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
        awake = false
      }
  }
}

private struct InlineFilmControls: View {
  let transport: TimelinePlayerController
  let end: Double
  let hasSound: Bool
  @Binding var scrubbing: Bool
  @State private var muted = false
  @State private var resumes = false

  var body: some View {
    let time = transport.currentTime >= end ? transport.duration : transport.currentTime
    HStack(spacing: 10) {
      Button(transport.isPlaying ? "Pause" : "Play", systemImage: transport.isPlaying ? "pause.fill" : "play.fill") {
        transport.togglePlay()
      }
      .font(.system(size: 15)).frame(width: 20)
      .help(transport.isPlaying ? "Pause" : "Play")
      Text(Self.clock(time))
      Slider(value: Binding(get: { time }, set: { transport.seek(to: min($0, end)) }), in: 0...max(transport.duration, 0.001)) { editing in
        scrubbing = editing
        if editing {
          resumes = transport.isPlaying
          transport.pause()
        } else if resumes {
          resumes = false
          transport.play()
        }
      }
      .controlSize(.mini)
      .accessibilityLabel("Playback position")
      .accessibilityValue(Self.clock(time))
      Text("-" + Self.clock(transport.duration.rounded(.down) - time.rounded(.down)))
      if hasSound {
        Button(muted ? "Unmute" : "Mute", systemImage: muted ? "speaker.slash.fill" : "speaker.wave.2.fill") {
          muted.toggle()
          transport.player.isMuted = muted
        }
        .frame(width: 20)
        .help(muted ? "Unmute" : "Mute")
      }
    }
    .labelStyle(.iconOnly).buttonStyle(.plain)
    .font(.caption.monospacedDigit())
    .padding(.horizontal, 14).frame(height: 36)
    .frame(maxWidth: 480)
    .background(.regularMaterial, in: Capsule())
    .contentShape(Capsule())
    // A near miss on a control shouldn't play or pause the picture behind it.
    .onTapGesture {}
    .disabled(transport.duration <= 0)
    .environment(\.colorScheme, .dark)
  }

  private static func clock(_ seconds: Double) -> String {
    Duration.seconds(max(0, seconds).rounded(.down)).formatted(.time(pattern: .minuteSecond))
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
