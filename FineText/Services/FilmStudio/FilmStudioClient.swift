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
  static let candidateBundleIDs = ["dev.flowcy.film-studio", "app.rxlab.film-studio", "app.rxlab.film-workflow"]
  let mcpEndpoint: URL

  init(port: Int = 47910) {
    self.mcpEndpoint = URL(string: "http://127.0.0.1:\(port)/mcp")!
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
    let payload: [String: Any] = [
      "jsonrpc": "2.0",
      "id": UUID().uuidString,
      "method": "tools/call",
      "params": [
        "name": name,
        "arguments": arguments,
      ],
    ]
    let response = try await postRPC(payload)
    if let error = response["error"] as? [String: Any], let msg = error["message"] as? String {
      throw FilmStudioError.toolError(msg)
    }
    guard let result = response["result"] as? [String: Any] else {
      throw FilmStudioError.mcpUnavailable("Missing tool result")
    }
    var flattened: [String: String] = [:]
    for (k, v) in result {
      flattened[k] = String(describing: v)
    }
    if let content = result["content"] as? [[String: Any]],
       let text = content.first?["text"] as? String,
       let data = text.data(using: .utf8),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      for (k, v) in json {
        flattened[k] = String(describing: v)
      }
    }
    return flattened
  }

  private func postRPC(_ body: [String: Any]) async throws -> [String: Any] {
    var request = URLRequest(url: mcpEndpoint, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    do {
      let (data, _) = try await URLSession.shared.data(for: request)
      guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw FilmStudioError.mcpUnavailable("Invalid JSON from Film Studio MCP server")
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
