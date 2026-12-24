import Foundation

/// Splits a long script so each recording stays short enough to keep its voice and pacing steady.
enum FilmNarration {
  /// About a minute of speech. Counting bytes gives Chinese and Japanese text shorter parts, since it takes longer to say.
  static let chunkBytes = 900
  /// A breath between two recordings.
  static let pause = 0.3

  /// Break at sentences, preferring the end of a paragraph. A script that fits is returned unchanged.
  static func chunks(_ script: String) -> [String] {
    guard script.utf8.count > chunkBytes else { return [script] }
    var sentences = [String]()
    script.enumerateSubstrings(in: script.startIndex..., options: [.bySentences, .substringNotRequired]) { _, _, range, _ in
      sentences.append(String(script[range]))
    }
    var chunks = [""]
    for sentence in sentences.flatMap({ $0.utf8.count > chunkBytes ? VideoTranslator.pieces($0, limit: chunkBytes) : [$0] }) {
      let current = chunks[chunks.count - 1]
      let full = current.utf8.count + sentence.utf8.count > chunkBytes
      if !current.trimmed.isEmpty, full || (current.utf8.count > chunkBytes / 2 && current.last?.isNewline == true) {
        chunks.append("")
      }
      chunks[chunks.count - 1] += sentence
    }
    // A stray closing line sounds detached when it is recorded alone.
    if chunks.count > 1, chunks[chunks.count - 1].utf8.count < chunkBytes / 8 { chunks[chunks.count - 2] += chunks.removeLast() }
    return chunks.map(\.trimmed).filter { !$0.isEmpty }
  }

  /// Used when a recording comes back without a length.
  static func estimatedSeconds(_ text: String) -> Double { max(1, Double(text.utf8.count) / 14) }
}

/// One chapter's score: new music, or an earlier chapter's theme brought back.
struct FilmScoreChapter: Sendable {
  var prompt: String
  /// Index of the earlier chapter whose theme returns.
  var reuse: Int?
  var start, end: Double
}

/// A stretch of film that one music take covers.
struct FilmScoreCue: Sendable {
  let chapter: Int
  let prompt: String
  let reuse: Int?
  var start, end: Double

  /// Film Studio's takes last 30 or 60 seconds. Stay just below, because some come back slightly short.
  static let longest = 58.0
  /// Shorter chapters continue the music before them.
  static let shortest = 12.0
  /// Bounds the credits one film can spend. Longer films bring back earlier takes, never the one that just played.
  static let maxTakes = 24

  /// A chapter longer than one take gets several that develop its theme, instead of a loop.
  static func cues(_ chapters: [FilmScoreChapter]) -> [Self] {
    var spans = [(chapter: Int, start: Double, end: Double)]()
    for (index, chapter) in chapters.enumerated() where chapter.end > chapter.start {
      if !spans.isEmpty, chapter.end - chapter.start < shortest {
        spans[spans.count - 1].end = chapter.end
      } else {
        spans.append((index, chapter.start, chapter.end))
      }
    }
    // The opening has nothing before it to continue, so a short one joins the next chapter.
    if spans.count > 1, spans[0].end - spans[0].start < shortest {
      spans[1].start = spans[0].start
      spans.removeFirst()
    }
    return spans.flatMap { span in
      let count = max(1, Int(((span.end - span.start) / longest).rounded(.up)))
      let length = (span.end - span.start) / Double(count)
      return (0..<count).map { part in
        let chapter = chapters[span.chapter]
        let direction = count == 1 ? "" : part == 0
          ? "\nThis opens a longer chapter. Leave room for the music to develop."
          : "\nPart \(part + 1) of \(count) of this chapter. Continue in the same key, tempo and instruments, but develop a new melody instead of repeating the opening."
        return Self(chapter: span.chapter, prompt: chapter.prompt + direction, reuse: chapter.reuse,
                    start: span.start + Double(part) * length,
                    end: part == count - 1 ? span.end : span.start + Double(part + 1) * length)
      }
    }
  }
}

extension FilmStudioClip {
  /// One track made of several recordings.
  init(kind: MediaAssetKind, filmID: String, parts: [FilmTrackPart], brief: String? = nil) {
    self.init(kind: kind, filmID: filmID, sourceID: parts.first?.source ?? "", duration: parts.last.map { $0.start + $0.duration })
    self.parts = parts
    self.brief = brief
    if kind == .narration { script = parts.map(\.text).joined(separator: "\n\n") }
    fileURL = parts.first?.fileURL
  }

  /// Where each recording plays. The render and the live preview both use this.
  func placements(through total: Double, fps: Int) -> [FilmTrackPart] {
    let grid = FilmFrameGrid(fps: fps)
    if !parts.isEmpty {
      return parts.compactMap { part in
        guard let span = grid.span(from: part.start, to: min(total, part.start + part.duration)) else { return nil }
        var placed = part
        placed.start = span.start
        placed.duration = min(span.duration, part.length)
        return placed
      }
    }
    let length = duration ?? total
    let repeats = loops ? grid.loops(of: length, through: total) : []
    return (repeats.isEmpty ? [(start: 0, duration: min(total, length))] : repeats).map {
      FilmTrackPart(source: sourceID, start: $0.start, duration: $0.duration, length: length, text: script ?? brief ?? "", fileURL: fileURL)
    }
  }

  /// Timed captions for this voice, or nil without a script.
  func srt(trim: Double) throws -> String? {
    if let captions { return captions }
    if !parts.isEmpty { return try FilmCaptions.srt(parts: parts, trim: trim) }
    return try script.map { try FilmCaptions.srt(script: $0, duration: duration ?? trim, trim: trim) }
  }

  /// Let the last take play on when the film got longer than its score.
  func extended(to total: Double) -> Self {
    guard let last = parts.last, last.start + last.duration < total else { return self }
    var clip = self
    clip.parts[parts.count - 1].duration = min(last.length, total - last.start)
    clip.duration = last.start + clip.parts[parts.count - 1].duration
    return clip
  }

  /// The music directions that apply to part of the film.
  func directions(in span: Range<Int>) -> String {
    guard !parts.isEmpty else { return brief ?? "" }
    var seen = Set<String>()
    return parts.filter { $0.start < Double(span.upperBound) && $0.start + $0.duration > Double(span.lowerBound) && seen.insert($0.text).inserted }
      .map { String(format: "From %.1fs: ", max($0.start, Double(span.lowerBound))) + $0.text }.joined(separator: "\n")
  }
}

#if os(macOS)
extension FilmStudioClient {
  /// A piece of script, and the earliest moment it may start.
  struct Passage: Sendable {
    let text: String
    var start = 0.0
  }

  struct Soundtrack: Sendable {
    let clip: FilmStudioClip
    let takes: [FilmStudioMediaResponse]
  }

  /// Record a script part by part. Takes that are already paid for are used first, and `keep` receives the list after each new one.
  func recordNarration(filmID: String?, passages: [Passage], instructions: String, provider: SpeechProvider? = nil,
                       canCreateFilm: Bool = true, saved: [FilmStudioMediaResponse] = [],
                       keep: ([FilmStudioMediaResponse]) async -> Void = { _ in }) async throws -> Soundtrack {
    let lines = passages.flatMap { passage in
      FilmNarration.chunks(passage.text).enumerated().map { Passage(text: $1, start: $0 == 0 ? passage.start : 0) }
    }
    var takes = saved
    var parts = [FilmTrackPart]()
    for (index, line) in lines.enumerated() {
      if index >= takes.count {
        try Task.checkCancellation()
        await AgentActivity.note(lines.count == 1 ? "Recording narration in Film Studio…"
          : "Recording narration part \(index + 1) of \(lines.count) in Film Studio…")
        let continuity = lines.count == 1 ? "" :
          "\nThis is part \(index + 1) of \(lines.count) of one continuous narration. Keep the same voice, pace and energy in every part."
        // Later parts must join the first one's project.
        takes.append(try await generateNarration(filmID: takes.first?.filmID ?? filmID, script: line.text,
          instructions: (instructions + continuity).trimmed, provider: provider, canCreateFilm: canCreateFilm && takes.isEmpty))
        await keep(takes)
      }
      let take = takes[index]
      let length = take.durationSeconds ?? FilmNarration.estimatedSeconds(line.text)
      let ready = parts.last.map { $0.start + $0.duration + FilmNarration.pause } ?? 0
      parts.append(FilmTrackPart(source: take.sourceID ?? "", start: max(line.start, ready), duration: length, length: length,
                                 text: line.text, fileURL: take.localFileURL))
    }
    guard let film = takes.first?.filmID else { throw FilmStudioError.toolError("Add a script to narrate.") }
    return Soundtrack(clip: FilmStudioClip(kind: .narration, filmID: film, parts: parts, brief: instructions),
                      takes: Array(takes.prefix(lines.count)))
  }

  /// Compose each chapter's music. A theme only returns where the chapter asks for it, and never directly after itself.
  func composeScore(filmID: String?, chapters: [FilmScoreChapter], modelID: String? = nil, canCreateFilm: Bool = true,
                    saved: [FilmStudioMediaResponse] = [],
                    keep: ([FilmStudioMediaResponse]) async -> Void = { _ in }) async throws -> Soundtrack {
    var queue = FilmScoreCue.cues(chapters)
    var takes = saved
    var parts = [FilmTrackPart]()
    /// Takes in the order they play, and by chapter.
    var played = [Int]()
    var used = [Int: [Int]]()
    var count = 0
    while !queue.isEmpty {
      let cue = queue.removeFirst()
      let need = cue.end - cue.start
      let theme = cue.reuse.flatMap { used[$0] } ?? []
      let position = used[cue.chapter]?.count ?? 0
      let index: Int
      if position < theme.count, theme[position] != played.last {
        index = theme[position]
      } else if count >= FilmScoreCue.maxTakes {
        // Bring back whichever take was heard longest ago.
        index = (0..<count).min { (played.lastIndex(of: $0) ?? -1) < (played.lastIndex(of: $1) ?? -1) } ?? 0
      } else {
        index = count
        count += 1
      }
      if index >= takes.count {
        try Task.checkCancellation()
        let total = index + 1 + queue.count
        await AgentActivity.note(total == 1 ? "Composing music in Film Studio…" : "Composing music \(index + 1) of up to \(total) in Film Studio…")
        takes.append(try await generateMusic(filmID: takes.first?.filmID ?? filmID, prompt: cue.prompt,
          durationSeconds: Int(need.rounded(.up)), modelID: modelID, canCreateFilm: canCreateFilm && takes.isEmpty))
        await keep(takes)
      }
      let take = takes[index]
      let length = take.durationSeconds ?? (need > 30 ? 60 : 30)
      let duration = min(need, length)
      parts.append(FilmTrackPart(source: take.sourceID ?? "", start: cue.start, duration: duration, length: length,
                                 text: cue.prompt, fileURL: take.localFileURL))
      played.append(index)
      used[cue.chapter, default: []].append(index)
      // A take can come back much shorter than requested. Continue with new music rather than a loop.
      if length >= 1, need - duration > FilmScoreCue.shortest {
        queue.insert(FilmScoreCue(chapter: cue.chapter, prompt: cue.prompt, reuse: cue.reuse, start: cue.start + duration, end: cue.end), at: 0)
      }
    }
    guard let film = takes.first?.filmID else { throw FilmStudioError.toolError("Describe the music to compose.") }
    return Soundtrack(clip: FilmStudioClip(kind: .music, filmID: film, parts: parts, brief: chapters.first?.prompt),
                      takes: Array(takes.prefix(count)))
  }
}
#endif
