import AppKit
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
  let jobID: String?
  let localFileURL: URL?
  let durationSeconds: Double?
  let status: FilmStudioJobState
  let message: String?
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
  case mcpUnavailable(String)
  case filmUnavailable(String)
  case unsupportedGenerator(String)
  case cloudTimeout(filmID: String, itemID: String, jobID: String)
  case localRenderInterrupted(filmID: String, itemID: String, reason: String)
  case toolError(String)

  var errorDescription: String? {
    switch self {
    case .notInstalled:
      return "Film Studio is not installed on this Mac."
    case .mcpUnavailable(let detail):
      return "Film Studio MCP server is unavailable: \(detail)"
    case .filmUnavailable(let id):
      return "Film document '\(id)' is not open in Film Studio."
    case .unsupportedGenerator(let tool):
      return "Film Studio does not expose '\(tool)' in this version. Import compatible media instead."
    case .cloudTimeout(_, _, let jobID):
      return "Connection interrupted while waiting for cloud job \(jobID). The existing job may still be running."
    case .localRenderInterrupted(_, _, let reason):
      return "Local render was interrupted (\(reason)). Restart locally to begin rendering again."
    case .toolError(let message):
      return message
    }
  }
}

/// Ensures two local video renders never compete for GPU/ANE resources simultaneously.
actor LocalVideoRenderQueue {
  static let shared = LocalVideoRenderQueue()
  private var isRendering = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private(set) var completedOrder: [String] = []

  func enqueue<T: Sendable>(label: String, _ operation: @Sendable () async throws -> T) async throws -> T {
    if isRendering {
      await withCheckedContinuation { continuation in
        waiters.append(continuation)
      }
    }
    isRendering = true
    defer {
      isRendering = false
      completedOrder.append(label)
      if !waiters.isEmpty {
        let next = waiters.removeFirst()
        next.resume()
      }
    }
    return try await operation()
  }
}

/// Protocol abstracting Film Studio MCP tools so both live Film Studio and deterministic test doubles share identical recovery logic.
protocol FilmStudioTransport: Sendable {
  func isInstalled() -> Bool
  func launchIfNeeded() async throws
  func listTools() async throws -> Set<String>
  func callTool(name: String, arguments: [String: String]) async throws -> [String: String]
}

/// Live local MCP client for Film Studio (`film-workflow`).
struct LiveFilmStudioTransport: FilmStudioTransport {
  static let downloadURL = URL(string: "https://cut.flowcy.dev")!
  static let candidateBundleIDs = ["rxlab.film-workflow", "dev.flowcy.film-studio", "app.rxlab.film-studio", "app.rxlab.film-workflow"]
  static let portKey = "filmStudioMCPPort"
  static let tokenAccount = "filmStudioMCPToken"
  static var configuredPort: Int {
    let port = DefaultsKey.store.integer(forKey: portKey)
    return (1024...65535).contains(port) ? port : 7711
  }

  private let port: Int?
  private let session: URLSession

  init(port: Int? = nil, session: URLSession = .shared) {
    self.port = port
    self.session = session
  }

  func isInstalled() -> Bool {
    for bundleID in Self.candidateBundleIDs {
      if NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil {
        return true
      }
    }
    return FileManager.default.fileExists(atPath: "/Applications/Film Studio.app")
  }

  func launchIfNeeded() async throws {
    guard isInstalled() else { throw FilmStudioError.notInstalled }
    if let appURL = Self.candidateBundleIDs.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first
      ?? (FileManager.default.fileExists(atPath: "/Applications/Film Studio.app") ? URL(fileURLWithPath: "/Applications/Film Studio.app") : nil)
    {
      let config = NSWorkspace.OpenConfiguration()
      config.activates = false
      _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
    }
  }

  func listTools() async throws -> Set<String> {
    let payload: [String: Any] = ["jsonrpc": "2.0", "id": UUID().uuidString, "method": "tools/list", "params": [:]]
    let response = try await postRPC(payload)
    guard let result = response["result"] as? [String: Any],
          let tools = result["tools"] as? [[String: Any]] else {
      throw FilmStudioError.mcpUnavailable("Malformed tools/list response")
    }
    return Set(tools.compactMap { $0["name"] as? String })
  }

  func callTool(name: String, arguments: [String: String]) async throws -> [String: String] {
    if name == "film_list" {
      let film = try await openFilm(id: nil)
      return ["id": film.id, "title": film.title, "path": film.path ?? ""]
    }
    if ["video_generate", "video_job_status", "video_resume"].contains(name) {
      return try await videoTool(name, arguments)
    }
    return try await call(name, arguments).mapValues { String(describing: $0) }
  }

  private func openFilm(id: String?) async throws -> FilmStudioDocument {
    let list = try await call("film_list", [:])
    let films = list["items"] as? [[String: Any]] ?? [list]
    let film = films.first { row in
      if let id { return row["id"] as? String == id }
      return row["isActive"] as? Bool == true || films.count == 1
    }
    guard let film, let filmID = film["id"] as? String, let path = film["path"] as? String, !path.isEmpty else {
      throw FilmStudioError.toolError("Open and select a film in Film Studio before generating a video.")
    }
    return FilmStudioDocument(id: filmID, title: film["name"] as? String ?? "Active Film", path: path)
  }

  /// Film Studio renders a library item. Always create a new item and pin it to the
  /// same document across preparation, rendering and any subsequent status checks.
  private func videoTool(_ name: String, _ args: [String: String]) async throws -> [String: String] {
    let film = try await openFilm(id: args["film_id"])
    var itemID = args["item_id"] ?? ""
    if name == "video_generate" {
      guard let duration = Int(args["duration"] ?? ""), (3...15).contains(duration) else {
        throw FilmStudioError.toolError("Choose a video duration between 3 and 15 seconds in the step inspector.")
      }
      let created = try await call("footage_create", ["film": film.id, "kind": "video", "name": "FineText Video"])
      guard let id = created["id"] as? String else { throw FilmStudioError.toolError("Missing video item ID.") }
      itemID = id
      let fields = ["prompt": args["prompt"] ?? "", "generationLocation": args["location"] ?? "cloud",
                    "googleAspectRatio": args["aspect_ratio"] ?? "16:9", "googleDuration": args["duration"] ?? "10"]
      let saved = try await call("footage_update", ["film": film.id, "footage_id": id, "fields": fields])
      guard saved["generationLocation"] as? String == fields["generationLocation"],
            saved["prompt"] as? String == fields["prompt"] else {
        throw FilmStudioError.toolError("Film Studio could not apply the video prompt or render location.")
      }
    }
    let target = ["film": film.id, "footage_id": itemID]
    var result = ["film_id": film.id, "item_id": itemID]
    var media: [String: Any]
    if name == "video_job_status" {
      let status = try await call(name, target)
      if status["pending"] as? Bool == true {
        result["status"] = "running"
        return result
      }
      let item = try await call("footage_get", target)
      media = (item["versions"] as? [[String: Any]])?.first ?? [:]
    } else {
      try Task.checkCancellation()
      do {
        media = try await call(name, target, timeout: 7200)
      } catch FilmStudioError.mcpUnavailable(let detail) {
        if args["location"] == "local" {
          throw FilmStudioError.localRenderInterrupted(filmID: film.id, itemID: itemID, reason: detail)
        }
        // Recovery is addressed by footage ID even when the server never sent a job ID.
        throw FilmStudioError.cloudTimeout(filmID: film.id, itemID: itemID, jobID: args["job_id"] ?? itemID)
      }
    }
    guard let relative = media["videoPath"] as? String, !relative.isEmpty, let path = film.path else {
      throw FilmStudioError.toolError("Film Studio returned no video. Check the item in Film Studio.")
    }
    let root = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    let file = root.appending(path: relative).standardizedFileURL.resolvingSymlinksInPath()
    guard file.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: file.path) else {
      throw FilmStudioError.toolError("The rendered video could not be found in the film package.")
    }
    result["path"] = file.path
    result["duration"] = (media["durationSeconds"] as? NSNumber)?.stringValue
    result["status"] = "completed"
    return result
  }

  private func call(_ name: String, _ args: [String: Any], timeout: TimeInterval = 20) async throws -> [String: Any] {
    let response = try await postRPC([
      "jsonrpc": "2.0", "id": UUID().uuidString, "method": "tools/call",
      "params": ["name": name, "arguments": args],
    ], timeout: timeout)
    guard let result = response["result"] as? [String: Any] else {
      throw FilmStudioError.mcpUnavailable("Missing tool result")
    }
    let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String
    if result["isError"] as? Bool == true { throw FilmStudioError.toolError(text ?? "Film Studio failed.") }
    if let structured = result["structuredContent"] as? [String: Any] { return structured }
    if let text, let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
      if let items = json as? [[String: Any]] { return ["items": items] }
      if let fields = json as? [String: Any] { return fields }
    }
    return result
  }

  private func postRPC(_ body: [String: Any], timeout: TimeInterval = 20) async throws -> [String: Any] {
    let endpoint = URL(string: "http://127.0.0.1:\(port ?? Self.configuredPort)/mcp")!
    var request = URLRequest(url: endpoint, timeoutInterval: timeout)
    let token = Keychain.get(account: Self.tokenAccount)
    if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    do {
      let (data, response) = try await session.data(for: request)
      if let http = response as? HTTPURLResponse, [401, 403].contains(http.statusCode) {
        throw FilmStudioError.toolError("Check the Film Studio token in FineText Settings → MCP.")
      }
      guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw FilmStudioError.mcpUnavailable("Invalid JSON from Film Studio MCP server")
      }
      if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
        throw FilmStudioError.toolError(message)
      }
      return json
    } catch let error as FilmStudioError {
      throw error
    } catch {
      throw FilmStudioError.mcpUnavailable(error.localizedDescription)
    }
  }
}

/// Coordinates Film Studio detection, explicit document targeting, tool discovery, cloud resume, local queuing, and local media import.
final class FilmStudioClient: Sendable {
  static let downloadURL = LiveFilmStudioTransport.downloadURL

  let transport: any FilmStudioTransport
  let renderQueue: LocalVideoRenderQueue

  init(transport: any FilmStudioTransport = LiveFilmStudioTransport(), renderQueue: LocalVideoRenderQueue = .shared) {
    self.transport = transport
    self.renderQueue = renderQueue
  }

  var isInstalled: Bool { transport.isInstalled() }

  func discoverFilms() async throws -> [FilmStudioDocument] {
    try await transport.launchIfNeeded()
    let raw = try await transport.callTool(name: "film_list", arguments: [:])
    if let id = raw["film_id"] ?? raw["id"] {
      return [FilmStudioDocument(id: id, title: raw["title"] ?? "Active Film", path: raw["path"])]
    }
    return []
  }

  func generateImage(filmID: String, prompt: String, aspectRatio: String) async throws -> FilmStudioMediaResponse {
    try await ensureTool("image_generate")
    let raw = try await transport.callTool(
      name: "image_generate",
      arguments: ["film_id": filmID, "prompt": prompt, "aspect_ratio": aspectRatio]
    )
    return parseMediaResponse(raw, fallbackFilmID: filmID)
  }

  func generateVideo(
    filmID: String,
    prompt: String,
    durationSeconds: Int,
    aspectRatio: String,
    location: MediaGenerationLocation
  ) async throws -> FilmStudioMediaResponse {
    try await ensureTool("video_generate")
    let execute: @Sendable () async throws -> FilmStudioMediaResponse = {
      let raw = try await self.transport.callTool(
        name: "video_generate",
        arguments: [
          "film_id": filmID,
          "prompt": prompt,
          "duration": String(durationSeconds),
          "aspect_ratio": aspectRatio,
          "location": location.rawValue,
        ]
      )
      return self.parseMediaResponse(raw, fallbackFilmID: filmID)
    }

    if location == .local {
      return try await renderQueue.enqueue(label: "\(filmID)-\(prompt.prefix(24))", execute)
    }
    return try await execute()
  }

  /// Checks `video_job_status` BEFORE ever offering or issuing a new generation request.
  /// If resumable, automatically calls `video_resume`.
  func checkAndResumeVideoJob(
    filmID: String,
    itemID: String,
    jobID: String
  ) async throws -> FilmStudioMediaResponse {
    try await ensureTool("video_job_status")
    let statusRaw = try await transport.callTool(
      name: "video_job_status",
      arguments: ["film_id": filmID, "item_id": itemID, "job_id": jobID]
    )
    let state = FilmStudioJobState(rawValue: statusRaw["status"] ?? "") ?? .running
    switch state {
    case .completed:
      return parseMediaResponse(statusRaw, fallbackFilmID: filmID, fallbackItemID: itemID, fallbackJobID: jobID)
    case .interruptedResumable, .running, .queued:
      try await ensureTool("video_resume")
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

  func generateNarration(filmID: String, script: String, voice: String = "default") async throws -> FilmStudioMediaResponse {
    try await ensureTool("narration_generate")
    let raw = try await transport.callTool(
      name: "narration_generate",
      arguments: ["film_id": filmID, "script": script, "voice": voice]
    )
    return parseMediaResponse(raw, fallbackFilmID: filmID)
  }

  func generateMusic(filmID: String, prompt: String, durationSeconds: Int) async throws -> FilmStudioMediaResponse {
    try await ensureTool("music_generate")
    let raw = try await transport.callTool(
      name: "music_generate",
      arguments: ["film_id": filmID, "prompt": prompt, "duration": String(durationSeconds)]
    )
    return parseMediaResponse(raw, fallbackFilmID: filmID)
  }

  /// Combines video, narration, and background music via Film Studio sequence tools (`sequence_create` / `sequence_add_clip` / `sequence_render`).
  func renderSequence(
    filmID: String,
    title: String,
    videoPath: String,
    narrationPath: String?,
    musicPath: String?,
    narrationVolume: Double = 1.0,
    musicVolume: Double = 0.2
  ) async throws -> FilmStudioMediaResponse {
    try await ensureTool("sequence_create")
    let created = try await transport.callTool(
      name: "sequence_create",
      arguments: ["film_id": filmID, "title": title]
    )
    let sequenceID = created["sequence_id"] ?? created["id"] ?? UUID().uuidString

    _ = try await transport.callTool(
      name: "sequence_add_clip",
      arguments: ["film_id": filmID, "sequence_id": sequenceID, "track": "video", "path": videoPath, "volume": "1.0"]
    )
    if let narrationPath {
      _ = try await transport.callTool(
        name: "sequence_add_clip",
        arguments: ["film_id": filmID, "sequence_id": sequenceID, "track": "narration", "path": narrationPath, "volume": String(narrationVolume)]
      )
    }
    if let musicPath {
      _ = try await transport.callTool(
        name: "sequence_add_clip",
        arguments: ["film_id": filmID, "sequence_id": sequenceID, "track": "music", "path": musicPath, "volume": String(musicVolume)]
      )
    }
    let rendered = try await transport.callTool(
      name: "sequence_render",
      arguments: ["film_id": filmID, "sequence_id": sequenceID]
    )
    return parseMediaResponse(rendered, fallbackFilmID: filmID)
  }

  /// Native AVFoundation local fallback compositor combining video + optional narration + optional music into a playable `.mov`/`.mp4` file.
  static func composeLocalVideo(
    videoURL: URL,
    narrationURL: URL?,
    musicURL: URL?,
    narrationVolume: Float = 1.0,
    musicVolume: Float = 0.2,
    trimEndSeconds: Double? = nil,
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
    let range = CMTimeRange(start: .zero, duration: targetDuration)

    if let sourceVideo = try await videoAsset.loadTracks(withMediaType: .video).first,
       let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
      try compVideo.insertTimeRange(range, of: sourceVideo, at: .zero)
    }

    var audioParams: [AVMutableAudioMixInputParameters] = []

    if let sourceAudio = try await videoAsset.loadTracks(withMediaType: .audio).first,
       let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
      try compAudio.insertTimeRange(range, of: sourceAudio, at: .zero)
    }

    if let narrationURL {
      let narrationAsset = AVURLAsset(url: narrationURL)
      let dur = CMTimeMinimum(try await narrationAsset.load(.duration), targetDuration)
      if let track = try await narrationAsset.loadTracks(withMediaType: .audio).first,
         let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
        try compTrack.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: track, at: .zero)
        let param = AVMutableAudioMixInputParameters(track: compTrack)
        param.setVolume(narrationVolume, at: .zero)
        audioParams.append(param)
      }
    }

    if let musicURL {
      let musicAsset = AVURLAsset(url: musicURL)
      let dur = CMTimeMinimum(try await musicAsset.load(.duration), targetDuration)
      if let track = try await musicAsset.loadTracks(withMediaType: .audio).first,
         let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
        try compTrack.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: track, at: .zero)
        let param = AVMutableAudioMixInputParameters(track: compTrack)
        param.setVolume(musicVolume, at: .zero)
        audioParams.append(param)
      }
    }

    let audioMix = AVMutableAudioMix()
    audioMix.inputParameters = audioParams

    try? FileManager.default.removeItem(at: outputURL)
    guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
      throw FilmStudioError.toolError("Could not initialize AVAssetExportSession.")
    }
    exporter.audioMix = audioMix
    try await exporter.export(to: outputURL, as: .mov)
    return outputURL
  }

  private func ensureTool(_ name: String) async throws {
    try await transport.launchIfNeeded()
    let available = try await transport.listTools()
    guard available.contains(name) else {
      throw FilmStudioError.unsupportedGenerator(name)
    }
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
      jobID: raw["job_id"] ?? fallbackJobID,
      localFileURL: url,
      durationSeconds: raw["duration"].flatMap(Double.init),
      status: status,
      message: raw["message"]
    )
  }
}
