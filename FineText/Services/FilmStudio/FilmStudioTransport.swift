import Foundation

private typealias Fields = [String: Any]

/// One scoped stdio session per operation. Snapshot reads and their revision-checked
/// writes share the same daemon, and disconnect commits the film before returning.
private final class FilmRPC {
  let writer: FileHandle
  let reader: FileHandle
  let flowcyBaseURL: String
  private var buffer = Data()
  private var serial = 0

  init(_ writer: FileHandle, _ reader: FileHandle, flowcyBaseURL: String) {
    self.writer = writer
    self.reader = reader
    self.flowcyBaseURL = flowcyBaseURL
  }

  @discardableResult
  func call(_ method: String, _ params: Fields = [:]) throws -> Fields {
    serial += 1
    var line = try JSONSerialization.data(withJSONObject: [
      "jsonrpc": "2.0", "id": serial, "method": method, "params": params
    ])
    line.append(10)
    try writer.write(contentsOf: line)
    while true {
      while !buffer.contains(10) {
        let bytes = reader.availableData
        guard !bytes.isEmpty else { throw FilmStudioError.cliUnavailable("The CLI stopped during \(method).") }
        buffer.append(bytes)
      }
      guard let end = buffer.firstIndex(of: 10) else { continue }
      let packet = try JSONSerialization.jsonObject(with: buffer[..<end]) as? Fields
      buffer.removeSubrange(...end)
      if packet?["method"] != nil { continue } // Progress and document notifications.
      guard let packet, packet["id"] as? Int == serial else {
        throw FilmStudioError.cliUnavailable("Unexpected response to \(method).")
      }
      if let error = packet["error"] as? Fields {
        let message = error["message"] as? String ?? "Film Studio CLI failed."
        switch error["code"] as? Int {
        case -32010: throw FilmStudioError.authenticationRequired
        case -32011: throw FilmStudioError.toolError("Check your Flowcy subscription and available credits.")
        case -32601: throw FilmStudioError.unsupportedGenerator(method)
        case _ where message == "film.locked":
          throw FilmStudioError.filmLocked
        case -32603 where method.hasPrefix("generate.") || method == "models.list":
          let operation = switch method {
          case "models.list": "load models"
          case "generate.resume": "resume video generation"
          default: "generate " + method.dropFirst("generate.".count)
          }
          var detail = "Flowcy couldn’t \(operation). \(message)"
          if let host = URL(string: flowcyBaseURL)?.host, ["localhost", "127.0.0.1"].contains(host) {
            detail += " Check that the local Flowcy server is running at \(flowcyBaseURL)."
          }
          throw FilmStudioError.toolError(detail)
        default: throw FilmStudioError.toolError(message)
        }
      }
      if method == "session.disconnect", packet["result"] is NSNull { return [:] }
      guard let result = packet["result"] as? Fields else {
        throw FilmStudioError.cliUnavailable("Missing result for \(method).")
      }
      return result
    }
  }

  func record(_ id: String, changes: Fields? = nil) throws -> Fields {
    let snapshot = try call("document.snapshot", ["entityIDs": [id]])
    guard var record = (snapshot["records"] as? [String: Fields])?[id],
          var fields = record["fields"] as? Fields, let revision = snapshot["revision"] as? Int else {
      throw FilmStudioError.toolError("Couldn’t find footage \(id) in this film.")
    }
    guard var changes else { return record }
    // Preserve the CLI's typed speaker defaults (including voice) and paragraph identity.
    if let speakers = changes["speakers"] as? [Fields], let speaker = speakers.first,
       let defaults = (fields["speakers"] as? [Fields])?.first {
      changes["speakers"] = [defaults.merging(speaker) { _, new in new }]
    }
    if let paragraphs = changes["paragraphs"] as? [Fields] {
      changes["paragraphs"] = paragraphs.map { ["id": UUID().uuidString, "emotion": ""].merging($0) { _, new in new } }
    }
    if let seconds = changes["googleDuration"] as? Int { changes["googleDuration"] = String(seconds) }
    fields.merge(changes) { _, new in new }
    fields["updatedAt"] = Date().timeIntervalSinceReferenceDate
    record["fields"] = fields
    // The document only keeps a copy of Composition.tsx. The renderer reads the files on disk before it.
    let files = (changes["compositionSource"] as? String).map(MotionFiles.init)
    if let files {
      fields["compositionSource"] = files.sources[MotionFiles.entry] ?? ""
      record["fields"] = fields
    }
    try call("document.applyChanges", [
      "expectedRevision": revision, "mutationID": UUID().uuidString,
      "changes": ["updated": [id: record], "deleted": []] as Fields
    ])
    if let files { try write(files, to: id) }
    return try self.record(id)
  }

  /// The composition's files. Nil when the CLI only knows Composition.tsx.
  private func files(_ id: String) throws -> MotionFiles? {
    do {
      let rows = try call("remotion.readFiles", ["footageID": id])["files"] as? [Fields] ?? []
      return MotionFiles(project: rows.compactMap { row in
        guard let path = row["path"] as? String, let source = row["source"] as? String else { return nil }
        return MotionFile(path: path, source: source)
      })
    } catch FilmStudioError.unsupportedGenerator { return nil }
  }

  /// Replace all files. One that is left over could still stop the compiler.
  private func write(_ files: MotionFiles, to id: String) throws {
    guard let saved = try self.files(id) else {
      guard files.isSingle else { throw FilmStudioCLI.outdated }
      try call("remotion.edit", ["footageID": id, "source": files.text])
      return
    }
    try call("remotion.writeFiles", [
      "footageID": id, "files": files.paths.map { ["path": $0, "source": files.sources[$0]!] },
      "deletePaths": saved.paths.filter { files.sources[$0] == nil }
    ])
  }

  func editTracks(_ id: String, edit: (inout [Fields]) throws -> Void) throws {
    let result = try call("sequence.get", ["sequenceID": id])
    guard var timeline = result["timeline"] as? Fields, var tracks = timeline["tracks"] as? [Fields],
          let revision = result["sequenceRevision"] as? Int else {
      throw FilmStudioError.cliUnavailable("Missing sequence timeline.")
    }
    try edit(&tracks)
    timeline["tracks"] = tracks
    try call("sequence.applyEdit", ["sequenceID": id, "timeline": timeline,
      "expectedSequenceRevision": revision, "mutationID": UUID().uuidString])
  }

  func take(_ id: String, item: String, kind: String) throws -> Fields {
    let row = try record(id)
    guard row["parentID"] as? String == item, row["kind"] as? String == kind + "Take",
          var fields = row["fields"] as? Fields else { throw FilmStudioError.noVideoJob }
    fields["sourceId"] = kind + ":" + id
    fields["model"] = fields["modelID"]
    for type in ["image", "audio", "video"] { fields[type + "Path"] = fields[type + "FilePath"] }
    return fields
  }

  func videoStatus(_ item: String) throws -> Fields {
    let status = try call("generate.status", ["footageID": item])
    if status["running"] as? Bool == true || status["pendingJobID"] as? String != nil {
      return ["status": "interruptedResumable"]
    }
    let items = try call("footage.list")["items"] as? [Fields]
    guard let takeID = items?.first(where: { $0["id"] as? String == item })?["activeTakeID"] as? String else {
      throw FilmStudioError.noVideoJob
    }
    return try take(takeID, item: item, kind: "video")
  }

  func perform(_ name: String, _ args: Fields) throws -> Fields {
    let item = (args["footage_id"] ?? args["item_id"]) as? String ?? ""
    let sequence = args["sequence_id"] as? String ?? ""
    switch name {
    case "footage_create":
      var result = try call("footage.create", ["name": args["name"] ?? "", "kind": args["kind"] ?? ""])
      result["sourceId"] = result["sourceID"]
      return result
    case "footage_get", "footage_update":
      let row = try record(item, changes: args["fields"] as? Fields)
      var fields = row["fields"] as? Fields ?? [:]
      if name == "footage_get", row["kind"] as? String == "remotion", let files = try files(item), !files.sources.isEmpty {
        fields["compositionSource"] = files.text
      }
      return fields
    case "remotion_take_screenshots":
      let fields = try record(item)["fields"] as? Fields
      let frames = ((fields?["durationSeconds"] as? NSNumber)?.doubleValue ?? 1) * (fields?["compositionFps"] as? Double ?? 30)
      let count = max(1, args["count"] as? Int ?? 1)
      let first = args["first_frame"] as? Int ?? 0
      let last = args["last_frame"] as? Int ?? Int(max(0, frames - 1))
      // The caller keeps frames it asked for. Otherwise this only checks that they render.
      let kept = args["output_dir"] as? String
      let folder = kept.map { URL(filePath: $0) } ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { if kept == nil { try? FileManager.default.removeItem(at: folder) } }
      let samples = args["frame_numbers"] as? [Int] ?? (0..<count).map { index in
        first + Int(Double(last - first) * Double(index) / Double(max(1, count - 1)))
      }
      for frame in samples {
        try Task.checkCancellation()
        try call("remotion.screenshot", ["footageID": item, "frame": frame, "outputDir": folder.path])
      }
      return [:]
    case "sequence_create":
      var result = try call("sequence.create", args.filter { $0.key != "film" })
      result["id"] = result["sequenceID"]
      return result
    case "sequence_add_track":
      let track = UUID().uuidString
      try editTracks(sequence) { tracks in
        guard let index = tracks.firstIndex(where: { $0["name"] as? String == "V1" }) else {
          throw FilmStudioError.toolError("Missing video track.")
        }
        var lane = tracks[index]
        lane["id"] = track
        lane["name"] = "V2"
        lane["clips"] = []
        tracks.insert(lane, at: index + 1)
      }
      return ["track_id": track]
    case "sequence_add_clip":
      var params: Fields = ["sequenceID": sequence]
      params["sourceID"] = args["source_id"]
      params["trackID"] = args["track"]
      params["start"] = args["start"]
      params["duration"] = args["duration"]
      return try call("sequence.addClip", params)
    case "sequence_render":
      var result = try call("sequence.render", ["sequenceID": sequence, "container": "mp4"])
      if let render = result["renderID"] as? String, let fields = try record(render)["fields"] as? Fields {
        result.merge(fields) { current, _ in current }
      }
      return result
    case "video_job_status":
      return try videoStatus(item)
    case "image_generate", "narration_generate", "music_generate", "video_generate", "video_resume":
      let kind = String(name.prefix { $0 != "_" })
      // Each generation creates a fresh item. Resume lets the CLI retrieve the
      // original journal key, including jobs submitted by an earlier editor.
      var params: Fields = ["footageID": item]
      if name != "video_resume" { params["idempotencyKey"] = item }
      let result = try call(name == "video_resume" ? "generate.resume" : "generate." + kind, params)
      guard let id = result["takeID"] as? String else { throw FilmStudioError.toolError("Missing generated take.") }
      return try take(id, item: item, kind: kind)
    default: throw FilmStudioError.unsupportedGenerator(name)
    }
  }
}

/// The CLI locks an open project, so steps running in parallel take turns with the same film.
actor FilmSessions {
  static let shared = FilmSessions()
  private var queues: [String: LocalVideoRenderQueue] = [:]

  func queue(for film: String) -> LocalVideoRenderQueue {
    let key = film.lowercased()
    if let queue = queues[key] { return queue }
    let queue = LocalVideoRenderQueue()
    queues[key] = queue
    return queue
  }

  /// Another app can hold the film too. The CLI reports that while opening it, before
  /// any edit or paid request, so it's safe to wait a moment and try again.
  nonisolated func run<T: Sendable>(_ film: String, retryingAfter delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)],
                                    _ operation: @Sendable () async throws -> T) async throws -> T {
    try await queue(for: film).enqueue(label: film) {
      for delay in delays {
        do { return try await operation() }
        catch FilmStudioError.filmLocked { try await Task.sleep(for: delay) }
      }
      return try await operation()
    }
  }
}

struct LiveFilmStudioTransport: FilmStudioTransport {
  // Resolve at use time so installing or moving the CLI doesn't require relaunching FineText.
  var cli: FilmStudioCLI?
  var directory = FilmStudioClient.projectDirectory
  var flowcyBaseURL = FlowcyEndpoint.baseURL.absoluteString
  var token: @Sendable () async throws -> String = { throw FilmStudioError.authenticationRequired }

  func isInstalled() -> Bool { (cli ?? .current).installed }

  func checkConnection() async throws { _ = try await (cli ?? .current).version() }

  func checkCompositionFiles() throws {
    let cli = self.cli ?? .current
    guard !cli.installed || cli.writesFiles else { throw FilmStudioCLI.outdated }
  }

  private func session<T: Sendable>(film: String? = nil, cloud: Bool = false,
                                    _ action: @escaping @Sendable (FilmRPC) throws -> T) async throws -> T {
    guard let film else { return try await connect(film: nil, cloud: cloud, action) }
    return try await FilmSessions.shared.run(film) {
      try await connect(film: film, cloud: cloud, action)
    }
  }

  private func connect<T: Sendable>(film: String?, cloud: Bool,
                                    _ action: @escaping @Sendable (FilmRPC) throws -> T) async throws -> T {
    let cli = self.cli ?? .current
    try await cli.verify()
    let credential: String?
    do { credential = cloud ? try await token() : nil }
    catch is CancellationError { throw CancellationError() }
    catch { throw FilmStudioError.authenticationRequired }
    try Task.checkCancellation()
    return try await FilmProcess.run(cli.executable, ["serve", "--stdio", "--no-attach"], timeout: 7200) { input, output in
      let rpc = FilmRPC(input, output, flowcyBaseURL: flowcyBaseURL)
      var auth = ["mode": "host"]
      auth["accessToken"] = credential
      try rpc.call("initialize", ["protocolVersion": "1.0.0", "auth": auth, "flowcyBaseURL": flowcyBaseURL])
      let value: T
      do {
        if let film {
          guard let url = FilmStudioClient.savedProject(film, in: directory),
                let opened = try rpc.call("film.open", ["path": url.path])["filmID"] as? String,
                opened.caseInsensitiveCompare(film) == .orderedSame else {
            throw FilmStudioError.filmUnavailable(film)
          }
        }
        value = try action(rpc)
      } catch {
        _ = try? rpc.call("session.disconnect")
        throw error
      }
      try rpc.call("session.disconnect")
      return value
    }
  }

  func models(for capability: FilmModelCapability, refresh: Bool) async throws -> [FilmGenerationModel] {
    try await session(cloud: true) { rpc in
      guard let rows = try rpc.call("models.list", ["capability": capability.rawValue])["models"] as? [Fields] else {
        throw FilmStudioError.cliUnavailable("Missing \(capability.rawValue) model catalog.")
      }
      return try rows.map { row in
        var model = row
        let estimate = row["estimate"] as? Fields
        model["creditsPerUnit"] = estimate?["pointsPerUnit"]
        model["unit"] = estimate?["unit"]
        return try JSONDecoder().decode(FilmGenerationModel.self, from: JSONSerialization.data(withJSONObject: model))
      }
    }
  }

  func callTool(name: String, arguments: [String: any Sendable]) async throws -> [String: String] {
    guard isInstalled() else { throw FilmStudioError.notInstalled }
    if name == "film_create" {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let url = directory.appending(path: (arguments["name"] as? String ?? UUID().uuidString) + ".rxfilmstudio")
      return try await session { rpc in
        let info = try rpc.call("film.create", ["path": url.path])
        return ["id": info["filmID"] as? String ?? "", "path": url.path]
      }
    }
    guard let id = (arguments["film"] ?? arguments["film_id"]) as? String,
          let package = FilmStudioClient.savedProject(id, in: directory) else {
      throw FilmStudioError.filmUnavailable((arguments["film"] ?? arguments["film_id"]) as? String ?? "")
    }
    if name == "film_list" { return ["id": id, "path": package.path] }
    let recovering = name == "video_resume" || name == "video_job_status"
    do {
      return try await session(film: id, cloud: name.hasSuffix("_generate") || name == "video_resume") { rpc in
        let result = try rpc.perform(name, arguments)
        var fields = result.compactMapValues { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
        if recovering, fields["status"] == nil {
          guard let path = fields["videoPath"] else { throw FilmStudioError.noVideoJob }
          fields["path"] = try FilmStudioClient.mediaFile(path, in: package).path
          fields["duration"] = fields["durationSeconds"]
          fields["status"] = "completed"
        }
        return fields
      }
    } catch FilmStudioError.cliUnavailable where name == "video_resume" {
      throw FilmStudioError.cloudTimeout(filmID: id, itemID: arguments["item_id"] as? String ?? "",
                                         jobID: arguments["job_id"] as? String ?? "")
    }
  }

  func setVolume(_ volume: Double, of sourceID: String, sequence: String, film: String) async throws {
    try await session(film: film) { rpc in
      try rpc.editTracks(sequence) { tracks in
        for index in tracks.indices {
          guard var clips = tracks[index]["clips"] as? [Fields] else { continue }
          for i in clips.indices where (clips[i]["source"] as? Fields)?["id"] as? String == sourceID {
            clips[i]["volume"] = volume
          }
          tracks[index]["clips"] = clips
        }
      }
    }
  }
}
