import Foundation

/// What a video step has so far: its animation, sound and cutaways. The video window plays it before anything is rendered.
struct FilmPreview: Equatable, Sendable {
  enum Lane: Int, CaseIterable, Sendable { case cutaways, animation, narration, music }

  /// One clip on the timeline. A looping score has several.
  struct Clip: Equatable, Sendable {
    let lane: Lane
    let source: String
    let start, duration: Double
    var volume: Float = 1
  }

  let width, height, fps, seconds: Int
  /// The animation file. Nil until the agent has written one that passes FineText's checks.
  let animation: String?
  /// Local files for sound and cutaways, by Film Studio source.
  let files: [String: URL]
  let clips: [Clip]

  static let animationSource = "animation"

  init(width: Int, height: Int, fps: Int, seconds: Int, animation: String?, cuts: [MotionCut],
       audio: [FilmStudioClip], visuals: [FilmStudioClip]) {
    self.width = width
    self.height = height
    self.fps = fps
    self.seconds = seconds
    self.animation = animation
    let sources = (audio + visuals).filter { $0.fileURL != nil }
    files = Dictionary(sources.map { ($0.sourceID, $0.fileURL!) }, uniquingKeysWith: { $1 })

    // Follow the same placement as the render in FilmStudioClient.
    let grid = FilmFrameGrid(fps: fps), total = Double(seconds)
    var clips = [Clip]()
    if animation != nil { clips.append(Clip(lane: .animation, source: Self.animationSource, start: 0, duration: total)) }
    let quiet = audio.contains { $0.kind == .narration }
    for sound in audio where files[sound.sourceID] != nil {
      let music = sound.kind == .music
      let repeats = sound.loops ? grid.loops(of: sound.duration ?? 0, through: total) : []
      let spans = repeats.isEmpty ? [(start: 0, duration: min(total, sound.duration ?? total))] : repeats
      clips += spans.map {
        Clip(lane: music ? .music : .narration, source: sound.sourceID, start: $0.start, duration: $0.duration,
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
    return [
      "src/Composition.tsx": animation,
      "src/index.tsx": """
      import React from 'react';
      import {Composition, registerRoot} from 'remotion';
      import {MyComposition} from './Composition';

      registerRoot(() => <Composition id="Main" component={MyComposition} durationInFrames={\(max(1, seconds * fps))}
        fps={\(fps)} width={\(width)} height={\(height)} />);
      """,
    ]
  }
}
