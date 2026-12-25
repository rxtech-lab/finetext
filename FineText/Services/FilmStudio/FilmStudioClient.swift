import AVFoundation
import Foundation

struct FilmStudioDocument: Codable, Identifiable, Hashable, Sendable {
  let id: String
  let title: String
  let path: String?
}

struct FilmStudioMediaResponse: Sendable {
  let filmID: String
  let itemID: String
  var sourceID: String? = nil
  let jobID: String?
  let localFileURL: URL?
  let durationSeconds: Double?
  let status: FilmStudioJobState
  let message: String?
  var modelID: String?
  var width: Int?
  var height: Int?
  /// An encoded `LiveMotion`, for a composition that isn't rendered yet.
  var liveMotion: Data?
}

struct FilmStudioClip: Sendable {
  let kind: MediaAssetKind
  let filmID: String
  var sourceID: String
  var duration: Double?
  var width: Int?
  var height: Int?
  var script: String?
  var settings: FilmRenderSettings?
  var brief: String?
  /// Films saved before scores followed their chapters have one short take. Repeat it so they still play music throughout.
  var loops = false
  /// The recordings that make up this track. Empty for a single one that plays from the start.
  var parts: [FilmTrackPart] = []
  /// Timed SRT for this audio or localized picture.
  var captions: String?
  /// Saved files for this clip, one for each recording.
  var assetIDs: [UUID] = []
  /// The local media file, for previews.
  var fileURL: URL?
  var isCutaway: Bool { kind == .image || (kind == .video && sourceID.hasPrefix("video:")) }
}

enum FilmStudioJobState: String, Codable, Sendable {
  case queued
  case running
  case completed
  case interruptedResumable
  case interruptedRestartRequired
  case failed
}

enum FilmStudioError: LocalizedError, Sendable {
  case notInstalled
  case authenticationRequired
  case noActiveFilm
  case noVideoJob
  case cliUnavailable(String)
  case filmUnavailable(String)
  /// Another process has the project open.
  case filmLocked
  case unsupportedGenerator(String)
  case cloudTimeout(filmID: String, itemID: String, jobID: String)
  case localRenderInterrupted(filmID: String, itemID: String, reason: String)
  case toolError(String)
  /// Agent-written motion that needs a correction before it can render.
  case invalidComposition(String)

  enum Recovery {
    case install, connection, account, selectFilm, inspectStep
  }

  var recovery: Recovery {
    switch self {
    case .notInstalled: .install
    case .cliUnavailable: .connection
    case .authenticationRequired: .account
    case .noActiveFilm, .filmUnavailable: .selectFilm
    default: .inspectStep
    }
  }

  var errorDescription: String? {
    switch self {
    case .notInstalled:
      return "Install Film Studio CLI to run this step on your Mac."
    case .authenticationRequired:
      return "Sign in to Flowcy in FineText Settings to use cloud generation."
    case .noVideoJob:
      return "Film Studio found no pending job or completed take. Retry to start a new video."
    case .noActiveFilm:
      return "This operation requires a saved Film Studio project."
    case .cliUnavailable(let detail):
      return "Film Studio CLI is unavailable. \(detail)"
    case .filmUnavailable(let id):
      return "Restore the original project (\(id)) to Movies and try again."
    case .filmLocked:
      return "This Film Studio project is in use by another app. Close it there, then rerun this step."
    case .unsupportedGenerator(let tool):
      return "Film Studio does not expose '\(tool)' in this version. Import compatible media instead."
    case .cloudTimeout(_, _, let jobID):
      return "Connection interrupted while waiting for cloud job \(jobID). The existing job may still be running."
    case .localRenderInterrupted(_, _, let reason):
      return "Local render was interrupted (\(reason)). Restart locally to begin rendering again."
    case .toolError(let message):
      return message
    case .invalidComposition(let problem):
      return "The agent’s animation couldn’t be used. \(problem)"
    }
  }
}

#if os(macOS)
/// Ensures two local video renders never compete for GPU/ANE resources simultaneously.
actor LocalVideoRenderQueue {
  static let shared = LocalVideoRenderQueue()
  private var isRendering = false
  private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
  private(set) var completedOrder: [String] = []

  func enqueue<T: Sendable>(label: String, _ operation: @Sendable () async throws -> T) async throws -> T {
    if isRendering {
      let id = UUID()
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          waiters.append((id, continuation))
        }
      } onCancel: {
        Task { await self.cancelWaiter(id) }
      }
    }
    isRendering = true
    defer {
      completedOrder.append(label)
      if !waiters.isEmpty {
        let next = waiters.removeFirst()
        next.continuation.resume()
      } else {
        isRendering = false
      }
    }
    try Task.checkCancellation()
    return try await operation()
  }

  private func cancelWaiter(_ id: UUID) {
    guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
    waiters.remove(at: index).continuation.resume(throwing: CancellationError())
  }
}

/// FineText's workflow operations, independent of the CLI wire format.
protocol FilmStudioTransport: Sendable {
  func isInstalled() -> Bool
  func checkConnection() async throws
  /// Throws when the installed CLI can't save a composition as several files.
  func checkCompositionFiles() throws
  func models(for capability: FilmModelCapability, refresh: Bool) async throws -> [FilmGenerationModel]
  func callTool(name: String, arguments: [String: any Sendable]) async throws -> [String: String]
  func setVolume(_ volume: Double, of sourceID: String, sequence: String, film: String) async throws
}

extension FilmStudioTransport {
  func checkConnection() async throws {}
  func checkCompositionFiles() throws {}
  func setVolume(_ volume: Double, of sourceID: String, sequence: String, film: String) async throws {}
}

/// Coordinates explicit document targeting, cloud recovery and local rendering.
final class FilmStudioClient: Sendable {
  let transport: any FilmStudioTransport
  let renderQueue: LocalVideoRenderQueue

  init(transport: any FilmStudioTransport = LiveFilmStudioTransport(), renderQueue: LocalVideoRenderQueue = .shared) {
    self.transport = transport
    self.renderQueue = renderQueue
  }

  var isInstalled: Bool { transport.isInstalled() }

  func checkConnection() async throws {
    try await transport.checkConnection()
  }

  /// Timeline sources and pending jobs always belong to their original film.
  private func document(_ id: String?, canCreate: Bool = false) async throws -> FilmStudioDocument {
    try Task.checkCancellation()
    guard isInstalled else { throw FilmStudioError.notInstalled }
    if let id {
      do {
        let listed = try await transport.callTool(name: "film_list", arguments: ["film": id])
        return try validatedDocument(listed, expectedID: id)
      } catch FilmStudioError.filmUnavailable where canCreate {}
    }
    guard canCreate else { throw FilmStudioError.noActiveFilm }
    let created = try await transport.callTool(name: "film_create", arguments: [
      "name": "FineText " + UUID().uuidString.prefix(8)
    ])
    return try validatedDocument(created)
  }

  private func validatedDocument(_ raw: [String: String], expectedID: String? = nil) throws -> FilmStudioDocument {
    guard let filmID = raw["id"], !filmID.isEmpty, let path = raw["path"], !path.isEmpty else {
      throw FilmStudioError.toolError("Film Studio returned an incomplete project. Check the project in Film Studio.")
    }
    if let expectedID, expectedID != filmID { throw FilmStudioError.filmUnavailable(expectedID) }
    return FilmStudioDocument(id: filmID, title: raw["name"] ?? raw["title"] ?? "", path: path)
  }

  private func createItem(_ kind: String, in film: FilmStudioDocument, name: String? = nil, fields: [String: any Sendable]) async throws -> (id: String, source: String?) {
    try Task.checkCancellation()
    let created = try await transport.callTool(name: "footage_create", arguments: [
      "film": film.id, "kind": kind, "name": name ?? ("FineText " + kind.capitalized)
    ])
    guard let id = created["id"], !id.isEmpty else { throw FilmStudioError.toolError("Missing Film Studio item ID.") }
    let saved = try await transport.callTool(name: "footage_update", arguments: [
      "film": film.id, "footage_id": id, "fields": fields
    ])
    if kind == "video" {
      guard saved["googleModel"] == fields["googleModel"] as? String,
            saved["generationLocation"] == "cloud", saved["googleAspectRatio"] == fields["googleAspectRatio"] as? String,
            saved["googleDuration"].flatMap(Int.init) == fields["googleDuration"] as? Int else {
        throw FilmStudioError.toolError("Film Studio didn’t accept the selected video settings. Refresh the model list.")
      }
    }
    for key in ["subscriptionModel", "provider"] {
      if let selected = fields[key] as? String, saved[key] != selected {
        throw FilmStudioError.toolError("Film Studio didn’t accept the selected \(kind) generator. Refresh models or update the CLI.")
      }
    }
    return (id, saved["sourceId"] ?? created["sourceId"])
  }

  static func mediaFile(_ value: String, in package: URL) throws -> URL {
    let root = URL(fileURLWithPath: package.path, isDirectory: true).resolvingSymlinksInPath()
    let file = URL(fileURLWithPath: value, relativeTo: root).absoluteURL.standardizedFileURL.resolvingSymlinksInPath()
    guard file.path.hasPrefix(root.path + "/"), FileManager.default.isReadableFile(atPath: file.path),
          (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
      throw FilmStudioError.toolError("Couldn’t find the output file inside the selected film.")
    }
    return file
  }

  private func media(_ result: [String: String], pathKey: String, film: FilmStudioDocument,
                     item: String, source: String?) throws -> FilmStudioMediaResponse {
    guard let path = film.path, let value = result[pathKey], !value.isEmpty else {
      throw FilmStudioError.toolError("Film Studio returned no media file. Check the item in Film Studio.")
    }
    let file = try Self.mediaFile(value, in: URL(fileURLWithPath: path))
    return FilmStudioMediaResponse(filmID: film.id, itemID: item, sourceID: source, jobID: nil,
      localFileURL: file, durationSeconds: (result["duration"] ?? result["durationSeconds"]).flatMap(Double.init),
      status: .completed, message: nil, modelID: result["model"],
      width: result["width"].flatMap(Int.init), height: result["height"].flatMap(Int.init))
  }

  func videoModels(refresh: Bool = false) async throws -> [FilmGenerationModel] {
    try await models(for: .video, refresh: refresh)
  }

  func models(for capability: FilmModelCapability, refresh: Bool = false) async throws -> [FilmGenerationModel] {
    let models = try await transport.models(for: capability, refresh: refresh)
    guard !models.isEmpty else {
      throw FilmStudioError.toolError("No \(capability.rawValue) models available. Check your Flowcy sign-in and refresh.")
    }
    return models
  }

  func generateModelVideo(filmID: String?, model: FilmGenerationModel, prompt: String,
                          aspect: String, seconds: Int,
                          checkpoint: StepExecutionInput.VideoCheckpoint?) async throws -> FilmStudioMediaResponse {
    let film = try await document(filmID, canCreate: true)
    let item = try await createItem("video", in: film, fields: [
      "generationLocation": "cloud", "googleModel": model.id, "prompt": prompt,
      "googleAspectRatio": aspect, "googleDuration": seconds, "googleResolution": "720p"
    ])
    try Task.checkCancellation()
    try await checkpoint?(film.id, item.id, model.id)
    do {
      let take = try await transport.callTool(name: "video_generate", arguments: ["film": film.id, "footage_id": item.id])
      guard let source = take["sourceId"], source.hasPrefix("video:") else {
        throw FilmStudioError.toolError("Film Studio didn’t return a video take.")
      }
      var response = try media(take, pathKey: "videoPath", film: film, item: item.id, source: source)
      response.modelID = response.modelID ?? model.id
      return response
    } catch FilmStudioError.cliUnavailable {
      // Film Studio addresses pending jobs by footage ID even before it returns a provider job ID.
      throw FilmStudioError.cloudTimeout(filmID: film.id, itemID: item.id, jobID: item.id)
    } catch is CancellationError {
      throw FilmStudioError.cloudTimeout(filmID: film.id, itemID: item.id, jobID: item.id)
    }
  }

  func generateVideo(filmID: String?, composition: FilmStudioComposition,
                     audio: [FilmStudioClip] = []) async throws -> FilmStudioMediaResponse {
    let video = try await stage(composition, filmID: filmID, audio: audio)
    return try await render(composition, video: video, audio: audio)
  }

  /// Save the composition in Film Studio and compile it. Pass `replacing` to correct an earlier
  /// attempt in place, so a rejected draft never leaves extra items in the project.
  func stage(_ composition: FilmStudioComposition, filmID: String?, audio: [FilmStudioClip] = [],
             replacing previous: FilmStudioClip? = nil, translationTitle: String? = nil) async throws -> FilmStudioClip {
    let film = try await document(previous?.filmID ?? filmID,
                                  canCreate: previous == nil && translationTitle == nil && composition.cuts.isEmpty && audio.isEmpty)
    let fields: [String: any Sendable] = [
      "prompt": composition.instructions, "text": composition.script,
      "durationSeconds": composition.seconds, "compositionWidth": composition.width,
      "compositionHeight": composition.height, "compositionFps": composition.fps,
      "compositionSource": try composition.source()
    ]
    let source: String
    if let previous {
      source = previous.sourceID
      _ = try await transport.callTool(name: "footage_update", arguments: [
        "film": film.id, "footage_id": Self.itemID(source), "fields": fields
      ])
    } else {
      let item = try await createItem("remotion", in: film, name: translationTitle, fields: fields)
      guard let created = item.source, created.hasPrefix("remotion:") else {
        throw FilmStudioError.toolError("Film Studio didn’t return a Remotion timeline source.")
      }
      source = created
    }
    return FilmStudioClip(kind: .video, filmID: film.id, sourceID: source, duration: Double(composition.seconds))
  }

  func render(_ composition: FilmStudioComposition, video: FilmStudioClip,
              audio: [FilmStudioClip]) async throws -> FilmStudioMediaResponse {
    let film = try await document(video.filmID)
    return try await renderQueue.enqueue(label: film.id) {
      try await self.render(film, title: "FineText " + composition.mode.title, video: video, audio: audio,
        width: composition.width, height: composition.height, fps: composition.fps, cuts: composition.cuts)
    }
  }

  private static func itemID(_ source: String) -> String { String(source.dropFirst("remotion:".count)) }

  /// Render test frames so the agent can fix compile and runtime errors before the full export.
  func checkComposition(_ video: FilmStudioClip, frames: Range<Int>? = nil) async throws {
    try await renderQueue.enqueue(label: video.filmID) {
      do {
        var arguments: [String: any Sendable] = [
          "film": video.filmID, "footage_id": Self.itemID(video.sourceID), "count": 6
        ]
        if let frames {
          arguments["first_frame"] = frames.lowerBound
          arguments["last_frame"] = frames.upperBound - 1
        }
        _ = try await self.transport.callTool(name: "remotion_take_screenshots", arguments: arguments)
      } catch FilmStudioError.toolError(let message) {
        throw FilmStudioError.invalidComposition(MotionSource.problem(message) ?? MotionSource.readable(message))
      }
    }
  }

  /// Decode review thumbnails directly so a long film never holds dozens of full-resolution bitmaps.
  func frames(of video: FilmStudioClip, fps: Int, count: Int, numbers: [Int]? = nil, thumbnailSize: Int? = nil) async throws -> [FilmFrame] {
    let folder = FileManager.default.temporaryDirectory.appending(path: "FineText-Frames-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    try await renderQueue.enqueue(label: video.filmID) {
      var arguments: [String: any Sendable] = [
        "film": video.filmID, "footage_id": Self.itemID(video.sourceID), "count": count, "output_dir": folder.path
      ]
      arguments["frame_numbers"] = numbers
      _ = try await self.transport.callTool(name: "remotion_take_screenshots", arguments: arguments)
    }
    // Film Studio names each file frame-<number>-<id>.png.
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    return files.compactMap { file -> FilmFrame? in
      let parts = file.lastPathComponent.split(separator: "-")
      guard file.pathExtension == "png", parts.count > 1, let frame = Int(parts[1]),
            let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
      let image: CGImage?
      if let thumbnailSize {
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
          kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: thumbnailSize,
          kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
      } else {
        image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
      }
      guard let image else { return nil }
      return FilmFrame(time: Double(frame) / Double(max(1, fps)), image: image)
    }.sorted { $0.time < $1.time }
  }

  struct EditableComposition: Sendable {
    let video: FilmStudioClip
    /// All files as `MotionFiles.text`.
    let source: String
    let width, height, fps, seconds: Int
  }

  func composition(_ video: FilmStudioClip) async throws -> EditableComposition {
    guard video.sourceID.hasPrefix("remotion:") else {
      throw FilmStudioError.toolError("Only Film Studio compositions can be edited. Rerun this step with Agent composition.")
    }
    let film = try await document(video.filmID)
    let item = try await transport.callTool(name: "footage_get", arguments: ["film": film.id, "footage_id": Self.itemID(video.sourceID)])
    guard let source = item["compositionSource"], let width = item["compositionWidth"].flatMap(Int.init),
          let height = item["compositionHeight"].flatMap(Int.init) else {
      throw FilmStudioError.toolError("Film Studio returned an incomplete composition.")
    }
    let seconds = item["durationSeconds"].flatMap(Double.init) ?? video.duration ?? 10
    let fps = item["compositionFps"].flatMap(Int.init) ?? 30
    guard let length = Int(exactly: seconds.rounded()), VideoLength.validSeconds.contains(length),
          fps > 0, length <= Int.max / fps else {
      throw FilmStudioError.invalidComposition("Invalid composition duration or frame rate.")
    }
    return EditableComposition(video: video, source: source, width: width, height: height, fps: fps, seconds: length)
  }

  /// Save an edit only if it compiles. Otherwise restore the version that works.
  func save(_ code: String, seconds: Int, allows3D: Bool, in current: EditableComposition,
            visuals: [FilmStudioClip]) async throws {
    guard VideoLength.validSeconds.contains(seconds), current.fps > 0, seconds <= Int.max / current.fps else {
      throw FilmStudioError.invalidComposition("Enter a valid duration in positive whole seconds.")
    }
    try MotionSource.check(code, allows3D: allows3D)
    let cuts = try MotionCut.read(source: current.source, visuals: visuals, seconds: Double(seconds))
    let source = try MotionSource.assemble(code, width: current.width, height: current.height, fps: current.fps,
                                           seconds: seconds, cuts: cuts)
    func update(_ source: String, _ seconds: Int) async throws {
      _ = try await transport.callTool(name: "footage_update", arguments: [
        "film": current.video.filmID, "footage_id": Self.itemID(current.video.sourceID),
        "fields": ["compositionSource": source, "durationSeconds": seconds] as [String: any Sendable]
      ])
    }
    try await update(source, seconds)
    do {
      try await checkComposition(current.video)
    } catch {
      try await update(current.source, current.seconds)
      throw error
    }
  }

  static var projectDirectory: URL {
    FineTextSession.current == .normal ? .moviesDirectory : FineTextSession.supportDirectory.appending(path: "Movies")
  }

  static func savedProject(_ filmID: String, in directory: URL = projectDirectory) -> URL? {
    let packages = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    return packages.first { package in
      guard package.pathExtension == "rxfilmstudio",
            let data = try? Data(contentsOf: package.appending(path: "Document.json")),
            let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
      return (metadata["id"] as? String)?.caseInsensitiveCompare(filmID) == .orderedSame
    }
  }

  func renderSequence(video: FilmStudioClip, audio: [FilmStudioClip], title: String,
                      settings: FilmRenderSettings = FilmRenderSettings(),
                      visuals: [FilmStudioClip] = []) async throws -> FilmStudioMediaResponse {
    let editable = video.sourceID.hasPrefix("remotion:")
    let film = try await document(video.filmID)
    var size = (video.width, video.height)
    var sourceFPS = video.settings?.fps
    var editList: [MotionCut] = []
    if editable {
      let item = try await transport.callTool(name: "footage_get", arguments: ["film": film.id, "footage_id": Self.itemID(video.sourceID)])
      size = (item["compositionWidth"].flatMap(Int.init), item["compositionHeight"].flatMap(Int.init))
      sourceFPS = item["compositionFps"].flatMap(Int.init) ?? sourceFPS
      editList = try MotionCut.read(source: item["compositionSource"] ?? "",
        visuals: visuals.filter { $0.filmID == video.filmID }, seconds: video.duration ?? 0)
    }
    guard let sourceWidth = size.0, let sourceHeight = size.1 else {
      throw FilmStudioError.toolError("Missing video dimensions for the selected take.")
    }
    let (width, height) = try settings.dimensions(width: sourceWidth, height: sourceHeight)
    let fps = settings.fps ?? sourceFPS ?? 30
    let cuts = editList
    return try await renderQueue.enqueue(label: film.id) {
      try await self.render(film, title: title, video: video, audio: audio, width: width, height: height,
                            fps: fps, cuts: cuts)
    }
  }

  private func render(_ film: FilmStudioDocument, title: String, video: FilmStudioClip,
                      audio: [FilmStudioClip], width: Int, height: Int, fps: Int,
                      cuts: [MotionCut]) async throws -> FilmStudioMediaResponse {
    guard audio.allSatisfy({ $0.filmID == film.id }) else {
      throw FilmStudioError.toolError("Choose video and audio from the same film.")
    }
    try Task.checkCancellation()
    let sequence = try await transport.callTool(name: "sequence_create", arguments: [
      "film": film.id, "name": title, "width": width, "height": height, "fps": fps
    ])
    guard let id = sequence["id"], !id.isEmpty else { throw FilmStudioError.toolError("Missing Film Studio sequence ID.") }
    // Film Studio inserts new video tracks below V1. Keep V1 above the
    // full-length, opaque animation so the cutaways are actually visible.
    var baseTrack = "V1"
    if !cuts.isEmpty {
      let track = try await transport.callTool(name: "sequence_add_track", arguments: [
        "film": film.id, "sequence_id": id, "kind": "video"
      ])
      guard let trackID = track["track_id"], !trackID.isEmpty else { throw MotionCut.invalid }
      baseTrack = trackID
    }
    let grid = FilmFrameGrid(fps: fps)
    for clip in [video] + audio {
      let track = clip.kind == .video ? baseTrack : clip.kind == .music ? "A2" : "A1"
      var args: [String: any Sendable] = ["film": film.id, "sequence_id": id, "source_id": clip.sourceID,
                                          "track": track, "start": 0]
      guard let total = video.duration ?? clip.parts.last.map({ $0.start + $0.duration }) else {
        _ = try await transport.callTool(name: "sequence_add_clip", arguments: args)
        continue
      }
      for part in clip.placements(through: total, fps: fps) {
        try Task.checkCancellation()
        args["source_id"] = part.source
        if part.start > 0 { args["start"] = part.start }
        args["duration"] = part.duration
        _ = try await transport.callTool(name: "sequence_add_clip", arguments: args)
      }
    }
    // Keep the score under the voice. Never export a mix that drowns it out.
    if let music = audio.first(where: { $0.kind == .music }), audio.contains(where: { $0.kind == .narration }) {
      for source in Set(music.parts.map(\.source) + [music.sourceID]) {
        try await transport.setVolume(0.2, of: source, sequence: id, film: film.id)
      }
    }
    for cut in cuts {
      try Task.checkCancellation()
      // A cutaway shorter than half a frame is never visible.
      guard let span = grid.span(from: cut.start, to: cut.end) else { continue }
      do {
        _ = try await transport.callTool(name: "sequence_add_clip", arguments: [
          "film": film.id, "sequence_id": id, "source_id": cut.source, "track": "V1",
          "start": span.start, "duration": span.duration
        ])
      } catch FilmStudioError.toolError(let message) where message.hasPrefix("Invalid clip") {
        // The agent chose this timing, so let it choose again.
        throw FilmStudioError.invalidComposition(
          "Film Studio rejected the cutaway from \(cut.start)s to \(cut.end)s. \(message). Change its timing.")
      }
    }
    try Task.checkCancellation()
    do {
      let result = try await transport.callTool(name: "sequence_render", arguments: [
        "film": film.id, "sequence_id": id, "format": "mp4"
      ])
      var response = try media(result, pathKey: "path", film: film, item: id, source: video.sourceID)
      response.width = response.width ?? width
      response.height = response.height ?? height
      return response
    } catch FilmStudioError.toolError(let message) where video.sourceID.hasPrefix("remotion:") {
      // Test frames can miss a frame that fails, so report those errors like compile errors.
      if let problem = MotionSource.problem(message) { throw FilmStudioError.invalidComposition(problem) }
      throw FilmStudioError.toolError(message)
    } catch FilmStudioError.cliUnavailable(let detail) {
      throw FilmStudioError.localRenderInterrupted(filmID: film.id, itemID: id, reason: detail)
    }
  }

  /// Checks `video_job_status` BEFORE ever offering or issuing a new generation request.
  /// If resumable, automatically calls `video_resume`.
  func checkAndResumeVideoJob(
    filmID: String,
    itemID: String,
    jobID: String
  ) async throws -> FilmStudioMediaResponse {
    _ = try await document(filmID)
    let statusRaw = try await transport.callTool(
      name: "video_job_status",
      arguments: ["film_id": filmID, "item_id": itemID, "job_id": jobID]
    )
    let state = FilmStudioJobState(rawValue: statusRaw["status"] ?? "") ?? .running
    switch state {
    case .completed:
      return parseMediaResponse(statusRaw, fallbackFilmID: filmID, fallbackItemID: itemID, fallbackJobID: jobID)
    case .interruptedResumable, .running, .queued:
      let resumed = try await transport.callTool(
        name: "video_resume",
        arguments: ["film_id": filmID, "item_id": itemID, "job_id": jobID]
      )
      return parseMediaResponse(resumed, fallbackFilmID: filmID, fallbackItemID: itemID, fallbackJobID: jobID)
    case .interruptedRestartRequired:
      throw FilmStudioError.localRenderInterrupted(
        filmID: filmID,
        itemID: itemID,
        reason: statusRaw["message"] ?? "Local render stopped before completion."
      )
    case .failed:
      throw FilmStudioError.toolError(statusRaw["message"] ?? "Video job failed.")
    }
  }

  private func generateAsset(_ kind: String, filmID: String?, canCreateFilm: Bool = true, fields: [String: any Sendable]) async throws -> FilmStudioMediaResponse {
    let tool = kind + "_generate"
    let film = try await document(filmID, canCreate: canCreateFilm)
    let (id, _) = try await createItem(kind, in: film, fields: fields)
    try Task.checkCancellation()
    let take = try await transport.callTool(name: tool, arguments: ["film": film.id, "footage_id": id])
    guard take["sourceId"]?.hasPrefix(kind + ":") == true else {
      throw FilmStudioError.toolError("Film Studio didn’t return a timeline source for the new take.")
    }
    return try media(take, pathKey: kind == "image" ? "imagePath" : "audioPath", film: film, item: id, source: take["sourceId"])
  }

  func generateImage(filmID: String?, prompt: String, aspectRatio: String) async throws -> FilmStudioMediaResponse {
    try await generateAsset("image", filmID: filmID, fields: ["prompt": prompt, "googleAspectRatio": aspectRatio])
  }

  func generateNarration(filmID: String?, script: String, instructions: String, provider: SpeechProvider? = nil,
                         canCreateFilm: Bool = true) async throws -> FilmStudioMediaResponse {
    let speakerID = UUID().uuidString
    var speaker = ["id": speakerID, "displayName": "Narrator"]
    if provider == .azure {
      // Film Studio builds SSML from voice and labels the take with azureVoice.
      // Omitting voice would leave the CLI's default Gemini speaker in the SSML.
      let voice = "en-US-AvaMultilingualNeural"
      speaker["voice"] = voice
      speaker["azureVoice"] = voice
    }
    var fields: [String: any Sendable] = [
      "speakers": [speaker],
      "paragraphs": [["speakerId": speakerID, "content": script]], "sceneDescription": instructions
    ]
    fields["provider"] = provider?.rawValue
    var response = try await generateAsset("narration", filmID: filmID, canCreateFilm: canCreateFilm, fields: fields)
    response.modelID = response.modelID ?? provider?.rawValue
    return response
  }

  func generateMusic(filmID: String?, prompt: String, durationSeconds: Int, modelID: String? = nil,
                     canCreateFilm: Bool = true) async throws -> FilmStudioMediaResponse {
    var fields: [String: any Sendable] = [
      "inputMode": "Prompt", "promptText": prompt, "generationType": "Instrumental",
      "musicLength": durationSeconds > 30 ? "1:00" : "0:30"
    ]
    fields["subscriptionModel"] = modelID
    var response = try await generateAsset("music", filmID: filmID, canCreateFilm: canCreateFilm, fields: fields)
    response.modelID = response.modelID ?? modelID
    return response
  }

  /// Native AVFoundation local fallback compositor combining video + optional narration + optional music into a playable `.mov`/`.mp4` file.
  static func composeLocalVideo(
    videoURL: URL,
    narrationURL: URL?,
    musicURL: URL?,
    narrationParts: [FilmTrackPart] = [],
    musicParts: [FilmTrackPart] = [],
    narrationVolume: Float = 1.0,
    musicVolume: Float = 0.2,
    trimEndSeconds: Double? = nil,
    settings: FilmRenderSettings = FilmRenderSettings(),
    outputURL: URL
  ) async throws -> URL {
    let composition = AVMutableComposition()
    let videoAsset = AVURLAsset(url: videoURL)
    let videoDuration = try await videoAsset.load(.duration)
    let targetDuration: CMTime
    if let trimEndSeconds, trimEndSeconds > 0 {
      targetDuration = CMTimeMinimum(videoDuration, CMTime(seconds: trimEndSeconds, preferredTimescale: 600))
    } else {
      targetDuration = videoDuration
    }
    guard targetDuration.isNumeric, targetDuration > .zero else {
      throw FilmStudioError.toolError("Choose a video with a valid duration.")
    }
    let range = CMTimeRange(start: .zero, duration: targetDuration)

    guard let sourceVideo = try await videoAsset.loadTracks(withMediaType: .video).first,
          let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
      throw FilmStudioError.toolError("Choose a file with a video track.")
    }
    try compVideo.insertTimeRange(range, of: sourceVideo, at: .zero)
    let transform = try await sourceVideo.load(.preferredTransform)
    let naturalSize = try await sourceVideo.load(.naturalSize)
    let bounds = CGRect(origin: .zero, size: naturalSize).applying(transform)
    let (width, height) = try settings.dimensions(width: Int(bounds.width.rounded()), height: Int(bounds.height.rounded()))
    let scale = CGAffineTransform(scaleX: CGFloat(width) / bounds.width, y: CGFloat(height) / bounds.height)
    let origin = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
    var layer = AVVideoCompositionLayerInstruction.Configuration(assetTrack: compVideo)
    layer.setTransform(transform.concatenating(origin).concatenating(scale), at: .zero)
    let instruction = AVVideoCompositionInstruction(configuration: .init(
      layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)], timeRange: range))
    let picture = AVVideoComposition(configuration: .init(
      frameDuration: CMTime(value: 1, timescale: CMTimeScale(settings.fps ?? 30)),
      instructions: [instruction], renderSize: CGSize(width: width, height: height)))

    var audioParams: [AVMutableAudioMixInputParameters] = []

    if let sourceAudio = try await videoAsset.loadTracks(withMediaType: .audio).first,
       let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
      try compAudio.insertTimeRange(range, of: sourceAudio, at: .zero)
    }

    // A single music file repeats under a longer video. A track with parts already covers its film.
    func recordings(_ parts: [FilmTrackPart], or url: URL?) throws -> [(url: URL, part: FilmTrackPart?)] {
      guard !parts.isEmpty else { return url.map { [($0, nil)] } ?? [] }
      return try parts.map { part in
        guard let file = part.fileURL else {
          throw FilmStudioError.toolError("Part of this track is missing from the library. Rerun the step that made it.")
        }
        return (file, part)
      }
    }
    let voices = try recordings(narrationParts, or: narrationURL).map { ($0.url, $0.part, narrationVolume, false) }
    let scores = try recordings(musicParts, or: musicURL).map { ($0.url, $0.part, musicVolume, $0.part == nil) }
    for (url, part, volume, loops) in voices + scores {
      let offset = CMTime(seconds: part?.start ?? 0, preferredTimescale: 600)
      guard offset < targetDuration else { continue }
      let asset = AVURLAsset(url: url)
      guard let track = try await asset.loadTracks(withMediaType: .audio).first,
            let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
        throw FilmStudioError.toolError("Couldn’t add audio from \(url.lastPathComponent). Choose a file with an audio track.")
      }
      let source = try await track.load(.timeRange)
      guard source.duration.isNumeric, source.duration > .zero else {
        throw FilmStudioError.toolError("The audio in \(url.lastPathComponent) has no playable duration.")
      }
      let length = part.map { CMTimeMinimum(source.duration, CMTime(seconds: $0.duration, preferredTimescale: 600)) } ?? source.duration
      var start = offset
      repeat {
        try Task.checkCancellation()
        let duration = CMTimeMinimum(length, targetDuration - start)
        try compTrack.insertTimeRange(CMTimeRange(start: source.start, duration: duration), of: track, at: start)
        start = start + duration
      } while loops && start < targetDuration
      let param = AVMutableAudioMixInputParameters(track: compTrack)
      param.setVolume(volume, at: .zero)
      audioParams.append(param)
    }

    let audioMix = AVMutableAudioMix()
    audioMix.inputParameters = audioParams

    try? FileManager.default.removeItem(at: outputURL)
    guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
      throw FilmStudioError.toolError("Could not initialize AVAssetExportSession.")
    }
    exporter.audioMix = audioMix
    exporter.videoComposition = picture
    try await exporter.export(to: outputURL, as: .mov)
    return outputURL
  }

  private func parseMediaResponse(
    _ raw: [String: String],
    fallbackFilmID: String,
    fallbackItemID: String? = nil,
    fallbackJobID: String? = nil
  ) -> FilmStudioMediaResponse {
    let url = raw["path"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    let status = FilmStudioJobState(rawValue: raw["status"] ?? "completed") ?? .completed
    return FilmStudioMediaResponse(
      filmID: raw["film_id"] ?? fallbackFilmID,
      itemID: raw["item_id"] ?? fallbackItemID ?? UUID().uuidString,
      sourceID: raw["sourceId"],
      jobID: raw["job_id"] ?? fallbackJobID,
      localFileURL: url,
      durationSeconds: raw["duration"].flatMap(Double.init),
      status: status,
      message: raw["message"], modelID: raw["model"],
      width: raw["width"].flatMap(Int.init), height: raw["height"].flatMap(Int.init)
    )
  }
}
#endif
