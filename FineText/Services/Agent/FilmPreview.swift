import AppKit
import Foundation

/// What a video step has so far: its animation, sound and cutaways. The video window plays it before anything is rendered.
struct FilmPreview: Codable, Equatable, Sendable {
  enum Lane: Int, CaseIterable, Codable, Sendable { case cutaways, animation, narration, music }

  /// One clip on the timeline. Narration and music can have several.
  struct Clip: Codable, Equatable, Sendable {
    let lane: Lane
    let source: String
    let start, duration: Double
    var volume: Float = 1
  }

  let width, height, fps, seconds: Int
  /// The animation's files as `MotionFiles.text`. Nil until the agent has written one that passes FineText's checks.
  var animation: String?
  /// Local files for sound and cutaways, by Film Studio source.
  var files: [String: URL]
  let clips: [Clip]

  static let animationSource = "animation"

  init(width: Int, height: Int, fps: Int, seconds: Int, animation: String?, cuts: [MotionCut],
       audio: [FilmStudioClip], visuals: [FilmStudioClip]) {
    self.width = width
    self.height = height
    self.fps = fps
    self.seconds = seconds
    self.animation = animation
    let sources = (audio + visuals).flatMap { clip in
      [(clip.sourceID, clip.fileURL)] + clip.parts.map { ($0.source, $0.fileURL) }
    }
    let files = Dictionary(sources.compactMap { source, url in url.map { (source, $0) } }, uniquingKeysWith: { $1 })
    self.files = files

    // Follow the same placement as the render in FilmStudioClient.
    let grid = FilmFrameGrid(fps: fps), total = Double(seconds)
    var clips = [Clip]()
    if animation != nil { clips.append(Clip(lane: .animation, source: Self.animationSource, start: 0, duration: total)) }
    let quiet = audio.contains { $0.kind == .narration }
    for sound in audio {
      let music = sound.kind == .music
      clips += sound.placements(through: total, fps: fps).filter { files[$0.source] != nil }.map {
        Clip(lane: music ? .music : .narration, source: $0.source, start: $0.start, duration: $0.duration,
             volume: music && quiet ? 0.2 : 1)
      }
    }
    for cut in cuts where files[cut.source] != nil {
      guard let span = grid.span(from: cut.start, to: cut.end) else { continue }
      clips.append(Clip(lane: .cutaways, source: cut.source, start: span.start, duration: span.duration))
    }
    self.clips = clips
  }

  init(_ composition: FilmStudioComposition, animation: String?, audio: [FilmStudioClip], visuals: [FilmStudioClip]) {
    self.init(width: composition.width, height: composition.height, fps: composition.fps, seconds: composition.seconds,
              animation: animation, cuts: composition.cuts, audio: audio, visuals: visuals)
  }

  /// A project the preview player can compile. It registers the component the way Film Studio does.
  var project: [String: String]? {
    guard let animation else { return nil }
    var project = MotionFiles(animation).sources
    project["src/index.tsx"] = """
      import React from 'react';
      import {Composition, registerRoot} from 'remotion';
      import {MyComposition} from './Composition';

      registerRoot(() => <Composition id="Main" component={MyComposition} durationInFrames={\(max(1, seconds * fps))}
        fps={\(fps)} width={\(width)} height={\(height)} />);
      """
    return project
  }
}

/// A motion video saved as its composition, sound and cutaways. It takes a few kilobytes and plays live.
/// FineText renders a movie only when a post or an export needs one.
struct LiveMotion: Codable, Sendable {
  var film: FilmPreview
  /// A small JPEG frame to show before it plays.
  var poster: Data?
  /// Library files for the sound and cutaways. A render needs them.
  var assetIDs: [UUID] = []

  init(film: FilmPreview, poster: Data?, assetIDs: [UUID] = []) {
    self.film = film
    self.poster = poster
    self.assetIDs = assetIDs
  }

  /// Nil for any other kind of file.
  init?(contentsOf url: URL) {
    guard url.pathExtension == MediaAsset.liveMotionExtension, let data = try? Data(contentsOf: url),
          var saved = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
    // The parts are in the same library folder, which can move.
    let folder = url.deletingLastPathComponent()
    saved.film.files = saved.film.files.mapValues { folder.appending(path: $0.lastPathComponent) }
    self = saved
  }
}

extension FilmStudioClient {
  /// Keep the validated source in drafts. Only workflows and exports need an encoded movie.
  func finishComposition(_ composition: FilmStudioComposition, video: FilmStudioClip, audio: [FilmStudioClip],
                         visuals: [FilmStudioClip], previewOnly: Bool) async throws -> FilmStudioMediaResponse {
    guard previewOnly else {
      await AgentActivity.note("Rendering the video…")
      return try await render(composition, video: video, audio: audio)
    }
    let film = FilmPreview(composition, animation: try composition.source(), audio: audio, visuals: visuals)
    await AgentActivity.show(film)
    let frames = try? await frames(of: video, fps: film.fps, count: 3)
    try Task.checkCancellation()
    let poster = (frames?.first?.image).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [:]) }
    let live = LiveMotion(film: film, poster: poster, assetIDs: visuals.flatMap(\.assetIDs))
    return FilmStudioMediaResponse(filmID: video.filmID, itemID: String(video.sourceID.dropFirst("remotion:".count)),
      sourceID: video.sourceID, jobID: nil, localFileURL: nil, durationSeconds: Double(film.seconds), status: .completed,
      message: nil, width: film.width, height: film.height, liveMotion: try JSONEncoder().encode(live))
  }
}
