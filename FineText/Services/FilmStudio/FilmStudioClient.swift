import AppKit
import AVFoundation
import Foundation

struct FilmStudioDocument: Codable, Identifiable, Hashable, Sendable {
  let id: String
  let title: String
  let path: String?
  var isOpen = true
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
}

struct FilmStudioClip: Sendable {
  let kind: MediaAssetKind
  let filmID: String
  let sourceID: String
  let duration: Double?
  var width: Int?
  var height: Int?
  var script: String?
  var settings: FilmRenderSettings?
  var brief: String?
  /// Generated scores are 30 or 60 seconds long. Repeat them under a longer agent film.
  var loops = false
  /// Timed captions saved with narration that was written for the film.
  var captions: String?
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
  case connectionRefused(port: Int)
  case authenticationRequired
  case noActiveFilm
  case noVideoJob
  case mcpUnavailable(String)
  case filmUnavailable(String)
  case unsupportedGenerator(String)
  case cloudTimeout(filmID: String, itemID: String, jobID: String)
  case localRenderInterrupted(filmID: String, itemID: String, reason: String)
  case toolError(String)
  /// Agent-written motion that needs a correction before it can render.
  case invalidComposition(String)

  enum Recovery {
    case install, connection, selectFilm, inspectStep
  }

  var recovery: Recovery {
    switch self {
    case .notInstalled: .install
    case .connectionRefused, .authenticationRequired, .mcpUnavailable: .connection
    case .noActiveFilm, .filmUnavailable: .selectFilm
    default: .inspectStep
    }
  }

  var errorDescription: String? {
    switch self {
    case .notInstalled:
      return "Film Studio is not installed on this Mac."
    case .connectionRefused(let port):
      return "FineText couldn’t reach Film Studio on port \(port). Check the port in Film Studio Settings → MCP."
    case .authenticationRequired:
      return "Film Studio rejected the connection. Check the bearer token in FineText Settings → MCP → Configure Connection."
    case .noVideoJob:
      return "Film Studio found no pending job or completed take. Retry to start a new video."
    case .noActiveFilm:
      return "This Film Studio version doesn’t offer automatic project creation. Update Film Studio or open a video project."
    case .mcpUnavailable(let detail):
      return "Film Studio MCP server is unavailable: \(detail)"
    case .filmUnavailable(let id):
      return "Film Studio couldn’t find the workflow’s project (\(id))."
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
      completedOrder.append(label)
      if !waiters.isEmpty {
        let next = waiters.removeFirst()
        next.resume()
      } else {
        isRendering = false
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
  func createLegacyFilm() async throws -> FilmStudioDocument?
  func videoModels(refresh: Bool) async throws -> [FilmVideoModel]
  func callTool(name: String, arguments: [String: any Sendable]) async throws -> [String: String]
  func setVolume(_ volume: Double, of sourceID: String, sequence: String, film: String) async throws
}

extension FilmStudioTransport {
  func createLegacyFilm() async throws -> FilmStudioDocument? { nil }
  func setVolume(_ volume: Double, of sourceID: String, sequence: String, film: String) async throws {}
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

  static var applicationURL: URL? {
    for bundleID in Self.candidateBundleIDs {
      if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) { return url }
    }
    return ["/Applications/film-workflow.app", "/Applications/Film Studio.app"]
      .first { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
  }

  func isInstalled() -> Bool { Self.applicationURL != nil }

  func launchIfNeeded() async throws {
    guard let appURL = Self.applicationURL else { throw FilmStudioError.notInstalled }
    if Self.candidateBundleIDs.contains(where: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }) {
      return
    }
    do {
      // Film Studio starts its MCP listener from the welcome or editor window.
      _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: .init())
    } catch {
      throw FilmStudioError.toolError("Couldn’t open Film Studio. \(error.localizedDescription)")
    }
  }

  func listTools() async throws -> Set<String> {
    let payload: [String: Any] = ["jsonrpc": "2.0", "id": UUID().uuidString, "method": "tools/list", "params": [:]]
    let response = try await postRPC(payload, discovery: true)
    guard let result = response["result"] as? [String: Any],
          let tools = result["tools"] as? [[String: Any]] else {
      throw FilmStudioError.mcpUnavailable("Malformed tools/list response")
    }
    return Set(tools.compactMap { $0["name"] as? String })
  }

  func videoModels(refresh: Bool) async throws -> [FilmVideoModel] {
    let result = try await call("models_list", ["capability": "video", "refresh": refresh])
    guard let rows = result["models"] as? [[String: Any]] else {
      throw FilmStudioError.mcpUnavailable("Missing video model catalog.")
    }
    return try JSONDecoder().decode([FilmVideoModel].self, from: JSONSerialization.data(withJSONObject: rows))
  }

  func callTool(name: String, arguments: [String: any Sendable]) async throws -> [String: String] {
    if name == "film_list" {
      let film = try await listedFilm(id: arguments["film"] as? String)
      return ["id": film.id, "title": film.title, "path": film.path ?? "", "isOpen": String(film.isOpen)]
    }
    if ["video_job_status", "video_resume"].contains(name) {
      return try await recoverVideoJob(name, arguments.compactMapValues { $0 as? String })
    }
    let slow = ["video_generate", "sequence_render", "narration_generate", "music_generate", "image_generate"]
    let timeout: TimeInterval = slow.contains(name) ? 7200 : name == "remotion_take_screenshots" ? 300 : 60
    let result = try await call(name, arguments, timeout: timeout)
    return result.compactMapValues { value in
      (value as? String) ?? (value as? NSNumber)?.stringValue
    }
  }

  func setVolume(_ volume: Double, of sourceID: String, sequence: String, film: String) async throws {
    let target = ["film": film, "sequence_id": sequence]
    guard var timeline = try await call("sequence_get", target)["timeline"] as? [String: Any],
          let tracks = timeline["tracks"] as? [[String: Any]] else {
      throw FilmStudioError.mcpUnavailable("Missing sequence timeline.")
    }
    timeline["tracks"] = tracks.map { track in
      var track = track
      track["clips"] = (track["clips"] as? [[String: Any]])?.map { clip in
        var clip = clip
        if (clip["source"] as? [String: Any])?["id"] as? String == sourceID { clip["volume"] = volume }
        return clip
      }
      return track
    }
    _ = try await call("sequence_set_timeline", ["film": film, "sequence_id": sequence, "timeline": timeline])
  }

  private func listedFilm(id: String?) async throws -> FilmStudioDocument {
    let list = try await call("film_list", [:])
    let films: [[String: Any]]
    if let items = list["items"] as? [[String: Any]], items.allSatisfy({ ($0["id"] as? String)?.isEmpty == false }) {
      films = items
    } else if list["items"] == nil, let singleID = list["id"] as? String, !singleID.isEmpty {
      films = [list]
    } else {
      throw FilmStudioError.mcpUnavailable("Malformed film_list response.")
    }
    let film: [String: Any]
    if let id {
      guard let match = films.first(where: { $0["id"] as? String == id }) else {
        throw FilmStudioError.filmUnavailable(id)
      }
      film = match
    } else {
      let open = films.filter { $0["isOpen"] as? Bool != false }
      guard let active = open.first(where: { $0["isActive"] as? Bool == true || open.count == 1 }) else {
        throw FilmStudioError.noActiveFilm
      }
      film = active
    }
    guard let filmID = film["id"] as? String, let path = film["path"] as? String, !path.isEmpty else {
      throw FilmStudioError.mcpUnavailable("Film Studio returned an incomplete project.")
    }
    return FilmStudioDocument(id: filmID, title: film["name"] as? String ?? "Active Film", path: path,
                              isOpen: film["isOpen"] as? Bool != false)
  }

  // Film Studio 1.14 opens a new format-2 package from Document.json and
  // initializes its own database. Never write into an existing package.
  static func newLegacyPackage(in directory: URL, id: UUID) throws -> URL {
    let url = directory.appending(path: "FineText \(id.uuidString.prefix(8)).rxfilmstudio", directoryHint: .isDirectory)
    let metadata: [String: Any] = ["id": id.uuidString, "formatVersion": 2, "appVersion": "1.14.0",
                                   "createdAt": ISO8601DateFormatter().string(from: Date())]
    let data = try JSONSerialization.data(withJSONObject: metadata)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    try data.write(to: url.appending(path: "Document.json"), options: .withoutOverwriting)
    return url
  }

  func createLegacyFilm() async throws -> FilmStudioDocument? {
    guard let app = Self.applicationURL, let bundle = Bundle(url: app),
          bundle.bundleIdentifier == "rxlab.film-workflow",
          bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == "1.14.0" else { return nil }
    let id = UUID()
    let directory = try FileManager.default.url(for: .moviesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let package = try Self.newLegacyPackage(in: directory, id: id)
    _ = try await NSWorkspace.shared.open([package], withApplicationAt: app, configuration: .init())
    // LaunchServices can return before the new document is registered.
    let deadline = ContinuousClock.now + .seconds(10)
    while true {
      try Task.checkCancellation()
      do {
        let film = try await listedFilm(id: id.uuidString)
        guard film.isOpen, let path = film.path,
              URL(fileURLWithPath: path).resolvingSymlinksInPath().path == package.resolvingSymlinksInPath().path else {
          throw FilmStudioError.toolError("Film Studio opened an unexpected project.")
        }
        return film
      } catch FilmStudioError.filmUnavailable where ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(250))
      }
    }
  }

  private func recoverVideoJob(_ name: String, _ args: [String: String]) async throws -> [String: String] {
    let film = try await listedFilm(id: args["film_id"])
    guard film.isOpen else { throw FilmStudioError.filmUnavailable(film.id) }
    let itemID = args["item_id"] ?? ""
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
      guard let versions = item["versions"] as? [[String: Any]] else {
        throw FilmStudioError.mcpUnavailable("Missing video take list.")
      }
      guard let take = versions.first else { throw FilmStudioError.noVideoJob }
      media = take
    } else {
      try Task.checkCancellation()
      do {
        media = try await call(name, target, timeout: 7200)
      } catch FilmStudioError.mcpUnavailable {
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
    result["sourceId"] = media["sourceId"] as? String
    result["model"] = media["model"] as? String
    result["width"] = (media["width"] as? NSNumber)?.stringValue
    result["height"] = (media["height"] as? NSNumber)?.stringValue
    result["path"] = file.path
    result["duration"] = (media["durationSeconds"] as? NSNumber)?.stringValue
    result["status"] = "completed"
    return result
  }

  private func call(_ name: String, _ args: [String: Any], timeout: TimeInterval = 20) async throws -> [String: Any] {
    let response = try await postRPC([
      "jsonrpc": "2.0", "id": UUID().uuidString, "method": "tools/call",
      "params": ["name": name, "arguments": args],
    ], timeout: timeout, discovery: name == "film_list")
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

  private func postRPC(_ body: [String: Any], timeout: TimeInterval = 20, discovery: Bool = false) async throws -> [String: Any] {
    let endpoint = URL(string: "http://127.0.0.1:\(port ?? Self.configuredPort)/mcp")!
    var request = URLRequest(url: endpoint, timeoutInterval: timeout)
    let token = Keychain.get(account: Self.tokenAccount)
    if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    do {
      let (data, response) = try await send(request, discovery: discovery)
      if let http = response as? HTTPURLResponse, [401, 403].contains(http.statusCode) {
        throw FilmStudioError.authenticationRequired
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
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw FilmStudioError.mcpUnavailable(error.localizedDescription)
    }
  }

  // LaunchServices can return before the MCP listener binds. Only retry read-only
  // discovery, never footage creation, updates, generation or job resumption.
  private func send(_ request: URLRequest, discovery: Bool) async throws -> (Data, URLResponse) {
    let deadline = ContinuousClock.now + .seconds(10)
    while true {
      try Task.checkCancellation()
      do {
        return try await session.data(for: request)
      } catch let error as URLError where discovery && error.code == .cannotConnectToHost {
        guard ContinuousClock.now < deadline else {
          throw FilmStudioError.connectionRefused(port: request.url?.port ?? Self.configuredPort)
        }
        try await Task.sleep(for: .milliseconds(400))
      }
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

  func checkConnection() async throws {
    try await ensureTool("footage_create")
  }

  /// Only independent generation can start in an empty replacement project.
  /// Timeline sources and pending jobs belong to their original film.
  private func document(_ id: String?, requiring tools: [String],
                        canCreate: Bool = false) async throws -> FilmStudioDocument {
    try await transport.launchIfNeeded()
    let available = try await transport.listTools()
    if let missing = tools.first(where: { !available.contains($0) }) {
      throw FilmStudioError.unsupportedGenerator(missing)
    }
    try Task.checkCancellation()
    if let id {
      let listed: [String: String]?
      do {
        listed = try await transport.callTool(name: "film_list", arguments: ["film": id])
      } catch FilmStudioError.filmUnavailable where canCreate {
        listed = nil
      }
      if let listed {
        guard listed["id"] == id else { throw FilmStudioError.filmUnavailable(id) }
        if listed["isOpen"] != "false" { return try validatedDocument(listed, expectedID: id) }
        guard available.contains("film_select") else { throw FilmStudioError.filmUnavailable(id) }
        let selected = try await transport.callTool(name: "film_select", arguments: ["film": id])
        return try validatedDocument(selected, expectedID: id)
      }
    }
    guard canCreate else { throw FilmStudioError.noActiveFilm }
    try Task.checkCancellation()
    if available.contains("film_create") {
      let created = try await transport.callTool(name: "film_create", arguments: [
        "name": "FineText " + UUID().uuidString.prefix(8)
      ])
      return try validatedDocument(created)
    }
    // Preserve legacy active-film selection for unbound runs only.
    if id == nil {
      do {
        return try validatedDocument(await transport.callTool(name: "film_list", arguments: [:]))
      } catch FilmStudioError.noActiveFilm {
        // A supported legacy build can open a new empty package.
      }
    }
    try Task.checkCancellation()
    if let created = try await transport.createLegacyFilm() { return created }
    if let id { throw FilmStudioError.filmUnavailable(id) }
    throw FilmStudioError.noActiveFilm
  }

  private func validatedDocument(_ raw: [String: String], expectedID: String? = nil) throws -> FilmStudioDocument {
    guard let filmID = raw["id"], !filmID.isEmpty, let path = raw["path"], !path.isEmpty else {
      throw FilmStudioError.toolError("Film Studio returned an incomplete project. Check the project in Film Studio.")
    }
    if let expectedID, expectedID != filmID { throw FilmStudioError.filmUnavailable(expectedID) }
    return FilmStudioDocument(id: filmID, title: raw["name"] ?? raw["title"] ?? "", path: path)
  }

  private func createItem(_ kind: String, in film: FilmStudioDocument, fields: [String: any Sendable]) async throws -> (id: String, source: String?) {
    try Task.checkCancellation()
    let created = try await transport.callTool(name: "footage_create", arguments: [
      "film": film.id, "kind": kind, "name": "FineText " + kind.capitalized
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
    return (id, saved["sourceId"] ?? created["sourceId"])
  }

  private func media(_ result: [String: String], pathKey: String, film: FilmStudioDocument,
                     item: String, source: String?) throws -> FilmStudioMediaResponse {
    guard let path = film.path, let value = result[pathKey], !value.isEmpty else {
      throw FilmStudioError.toolError("Film Studio returned no media file. Check the item in Film Studio.")
    }
    let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
    let file = URL(fileURLWithPath: value, relativeTo: root).absoluteURL.standardizedFileURL.resolvingSymlinksInPath()
    guard file.path.hasPrefix(root.path + "/"), FileManager.default.isReadableFile(atPath: file.path),
          (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
      throw FilmStudioError.toolError("Couldn’t find the output file inside the selected film.")
    }
    return FilmStudioMediaResponse(filmID: film.id, itemID: item, sourceID: source, jobID: nil,
      localFileURL: file, durationSeconds: (result["duration"] ?? result["durationSeconds"]).flatMap(Double.init),
      status: .completed, message: nil, modelID: result["model"],
      width: result["width"].flatMap(Int.init), height: result["height"].flatMap(Int.init))
  }

  func videoModels(refresh: Bool = false) async throws -> [FilmVideoModel] {
    try await ensureTool("models_list")
    let models = try await transport.videoModels(refresh: refresh)
    guard !models.isEmpty else {
      throw FilmStudioError.toolError("No video models available. Check your Film Studio sign-in and refresh.")
    }
    return models
  }

  func generateModelVideo(filmID: String?, model: FilmVideoModel, prompt: String,
                          aspect: String, seconds: Int,
                          checkpoint: StepExecutionInput.VideoCheckpoint?) async throws -> FilmStudioMediaResponse {
    let film = try await document(filmID, requiring: ["footage_create", "footage_update", "video_generate",
                                                      "video_job_status", "video_resume"], canCreate: true)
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
    } catch FilmStudioError.mcpUnavailable {
      // Film Studio addresses pending jobs by footage ID even before it returns a provider job ID.
      throw FilmStudioError.cloudTimeout(filmID: film.id, itemID: item.id, jobID: item.id)
    } catch is CancellationError {
      throw FilmStudioError.cloudTimeout(filmID: film.id, itemID: item.id, jobID: item.id)
    }
  }

  private static let sequenceTools = ["sequence_create", "sequence_add_clip", "sequence_render"]

  func generateVideo(filmID: String?, composition: FilmStudioComposition,
                     audio: [FilmStudioClip] = []) async throws -> FilmStudioMediaResponse {
    let video = try await stage(composition, filmID: filmID, audio: audio)
    return try await render(composition, video: video, audio: audio)
  }

  /// Save the composition in Film Studio and compile it. Pass `replacing` to correct an earlier
  /// attempt in place, so a rejected draft never leaves extra items in the project.
  func stage(_ composition: FilmStudioComposition, filmID: String?, audio: [FilmStudioClip] = [],
             replacing previous: FilmStudioClip? = nil) async throws -> FilmStudioClip {
    let tools = ["footage_create", "footage_update"] + Self.sequenceTools
    let film = try await document(previous?.filmID ?? filmID,
                                  requiring: composition.cuts.isEmpty ? tools : tools + ["sequence_add_track"],
                                  canCreate: previous == nil && composition.cuts.isEmpty && audio.isEmpty)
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
      let item = try await createItem("remotion", in: film, fields: fields)
      guard let created = item.source, created.hasPrefix("remotion:") else {
        throw FilmStudioError.toolError("Film Studio didn’t return a Remotion timeline source.")
      }
      source = created
    }
    return FilmStudioClip(kind: .video, filmID: film.id, sourceID: source, duration: Double(composition.seconds))
  }

  func render(_ composition: FilmStudioComposition, video: FilmStudioClip,
              audio: [FilmStudioClip]) async throws -> FilmStudioMediaResponse {
    let film = try await document(video.filmID, requiring: Self.sequenceTools)
    return try await renderQueue.enqueue(label: film.id) {
      try await self.render(film, title: "FineText " + composition.mode.title, video: video, audio: audio,
        width: composition.width, height: composition.height, fps: composition.fps, cuts: composition.cuts)
    }
  }

  private static func itemID(_ source: String) -> String { String(source.dropFirst("remotion:".count)) }

  /// Render test frames so the agent can fix compile and runtime errors before the full export.
  func checkComposition(_ video: FilmStudioClip) async throws {
    guard try await transport.listTools().contains("remotion_take_screenshots") else { return }
    try await renderQueue.enqueue(label: video.filmID) {
      do {
        _ = try await self.transport.callTool(name: "remotion_take_screenshots", arguments: [
          "film": video.filmID, "footage_id": Self.itemID(video.sourceID), "count": 6
        ])
      } catch FilmStudioError.toolError(let message) {
        throw FilmStudioError.invalidComposition(MotionSource.problem(message) ?? message)
      }
    }
  }

  struct EditableComposition: Sendable {
    let video: FilmStudioClip
    let source: String
    let width, height, fps, seconds: Int
  }

  func composition(_ video: FilmStudioClip) async throws -> EditableComposition {
    guard video.sourceID.hasPrefix("remotion:") else {
      throw FilmStudioError.toolError("Only Film Studio compositions can be edited. Rerun this step with Agent composition.")
    }
    let film = try await document(video.filmID, requiring: ["footage_get", "footage_update"])
    let item = try await transport.callTool(name: "footage_get", arguments: ["film": film.id, "footage_id": Self.itemID(video.sourceID)])
    guard let source = item["compositionSource"], let width = item["compositionWidth"].flatMap(Int.init),
          let height = item["compositionHeight"].flatMap(Int.init) else {
      throw FilmStudioError.toolError("Film Studio returned an incomplete composition.")
    }
    let seconds = item["durationSeconds"].flatMap(Double.init) ?? video.duration ?? 10
    return EditableComposition(video: video, source: source, width: width, height: height,
      fps: item["compositionFps"].flatMap(Int.init) ?? 30, seconds: max(1, Int(seconds.rounded())))
  }

  /// Save an edit only if it compiles. Otherwise restore the version that works.
  func save(_ code: String, seconds: Int, allows3D: Bool, in current: EditableComposition,
            visuals: [FilmStudioClip]) async throws {
    guard (1...300).contains(seconds) else { throw FilmStudioError.invalidComposition("Choose a duration from 1 to 300 seconds.") }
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

  /// Find a saved project without Film Studio running, then ask Film Studio for projects stored elsewhere.
  func openProject(_ filmID: String) async throws {
    guard let app = LiveFilmStudioTransport.applicationURL else { throw FilmStudioError.notInstalled }
    let package: URL
    if let saved = Self.savedProject(filmID) {
      package = saved
    } else {
      try await transport.launchIfNeeded()
      let film = try await transport.callTool(name: "film_list", arguments: ["film": filmID])
      guard let path = film["path"], FileManager.default.fileExists(atPath: path) else {
        throw FilmStudioError.filmUnavailable(filmID)
      }
      package = URL(fileURLWithPath: path)
    }
    _ = try await NSWorkspace.shared.open([package], withApplicationAt: app, configuration: .init())
  }

  static func savedProject(_ filmID: String, in directory: URL = .moviesDirectory) -> URL? {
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
    let film = try await document(video.filmID, requiring: editable ? ["footage_get"] + Self.sequenceTools : Self.sequenceTools)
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
    for clip in [video] + audio {
      let track = clip.kind == .video ? baseTrack : clip.kind == .music ? "A2" : "A1"
      var args: [String: any Sendable] = ["film": film.id, "sequence_id": id, "source_id": clip.sourceID,
                                          "track": track, "start": 0]
      if let duration = video.duration { args["duration"] = min(duration, clip.duration ?? duration) }
      _ = try await transport.callTool(name: "sequence_add_clip", arguments: args)
      guard clip.loops, let total = video.duration, let length = clip.duration, length >= 1 else { continue }
      var start = length
      while total - start > 0.1 {
        try Task.checkCancellation()
        args["start"] = start
        args["duration"] = min(length, total - start)
        _ = try await transport.callTool(name: "sequence_add_clip", arguments: args)
        start += length
      }
    }
    // Keep the score under the voice. A mix at full volume is still better than losing the render.
    if let music = audio.first(where: { $0.kind == .music }), audio.contains(where: { $0.kind == .narration }) {
      try? await transport.setVolume(0.2, of: music.sourceID, sequence: id, film: film.id)
    }
    for cut in cuts {
      try Task.checkCancellation()
      _ = try await transport.callTool(name: "sequence_add_clip", arguments: [
        "film": film.id, "sequence_id": id, "source_id": cut.source, "track": "V1",
        "start": cut.start, "duration": cut.end - cut.start
      ])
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
    } catch FilmStudioError.mcpUnavailable(let detail) {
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
    _ = try await document(filmID, requiring: ["video_job_status"])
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

  private func generateAsset(_ kind: String, filmID: String?, fields: [String: any Sendable]) async throws -> FilmStudioMediaResponse {
    let tool = kind + "_generate"
    let film = try await document(filmID, requiring: ["footage_create", "footage_update", tool], canCreate: true)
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

  func generateNarration(filmID: String?, script: String, instructions: String) async throws -> FilmStudioMediaResponse {
    let speaker = UUID().uuidString
    return try await generateAsset("narration", filmID: filmID, fields: [
      "speakers": [["id": speaker, "displayName": "Narrator"]],
      "paragraphs": [["speakerId": speaker, "content": script]], "sceneDescription": instructions
    ])
  }

  func generateMusic(filmID: String?, prompt: String, durationSeconds: Int) async throws -> FilmStudioMediaResponse {
    try await generateAsset("music", filmID: filmID, fields: [
      "inputMode": "Prompt", "promptText": prompt, "generationType": "Instrumental",
      "musicLength": durationSeconds > 30 ? "1:00" : "0:30"
    ])
  }

  /// Native AVFoundation local fallback compositor combining video + optional narration + optional music into a playable `.mov`/`.mp4` file.
  static func composeLocalVideo(
    videoURL: URL,
    narrationURL: URL?,
    musicURL: URL?,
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
    exporter.videoComposition = picture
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
