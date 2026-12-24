import CryptoKit
import Darwin
import Foundation
import Synchronization

/// The standalone release is a background-only bundle containing the CLI, workers and renderer.
struct FilmStudioCLI: Sendable {
  static var current: FilmStudioCLI {
    guard FineTextSession.current == .normal else {
      return FilmStudioCLI(bundle: FineTextSession.supportDirectory.appending(path: "FilmStudioCore.app"))
    }
    let home = URL.homeDirectory
    let preferred = home.appending(path: "Applications/FilmStudioCore.app")
    let launcher = home.appending(path: ".local/bin/filmstudio-core")
    let linked = launcher.resolvingSymlinksInPath()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let locations = [preferred, URL(fileURLWithPath: "/Applications/FilmStudioCore.app"), linked]
    return locations.filter { $0.lastPathComponent == "FilmStudioCore.app" }
      .map { FilmStudioCLI(bundle: $0, launcher: launcher) }.first(where: \.installed) ?? FilmStudioCLI(bundle: preferred)
  }
  let bundle: URL
  var launcher: URL?
  var executable: URL { bundle.appending(path: "Contents/MacOS/filmstudio-core") }
  var installed: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

  /// The first release that saves a composition as several files.
  static let filesVersion = "1.16.0"
  static let outdated = FilmStudioError.cliUnavailable("Update it to \(filesVersion) or later in Settings › Film Studio to create animations.")
  /// Read from the bundle, so it takes no launch. Each session still verifies the signature.
  var writesFiles: Bool {
    let info = NSDictionary(contentsOf: bundle.appending(path: "Contents/Info.plist"))
    guard let version = info?["CFBundleShortVersionString"] as? String else { return false }
    return version.compare(Self.filesVersion, options: .numeric) != .orderedAscending
  }

  struct Version: Decodable {
    let coreVersion: String
    let distribution: String
    let protocolVersion: String
  }

  struct Update: Decodable {
    let coreVersion: String
    let latestVersion: String
    let updateAvailable: Bool
  }

  struct Release: Decodable {
    let version: String
    let signature: Data
  }

  func verify() async throws {
    guard installed else { throw FilmStudioError.notInstalled }
    try await FilmProcess.run(URL(fileURLWithPath: "/usr/bin/codesign"),
      ["--verify", "--deep", "--strict", "-R=anchor apple generic and identifier \"rxlab.film-workflow.core\" and certificate leaf[subject.OU] = \"P9KK452K8P\"", bundle.path]) { _, _ in () }
  }

  func version() async throws -> String {
    guard installed else { throw FilmStudioError.notInstalled }
    let info = try await command(["--version"], as: Version.self)
    guard info.distribution == "standalone", info.protocolVersion.hasPrefix("1.") else {
      throw FilmStudioError.cliUnavailable("Incompatible CLI. Install the current standalone release.")
    }
    return info.coreVersion
  }

  func update(checkOnly: Bool) async throws -> Update {
    guard installed else { throw FilmStudioError.notInstalled }
    return try await command([checkOnly ? "check-update" : "update"], as: Update.self)
  }

  func uninstall(support: URL = FineTextSession.supportDirectory,
                 moveToTrash: @Sendable (URL) throws -> Void = {
                   try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
                 }) async throws {
    guard installed else { throw FilmStudioError.notInstalled }
    guard bundle.lastPathComponent == "FilmStudioCore.app",
          try bundle.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
      throw FilmStudioError.toolError("Select the original FilmStudioCore.app in Finder to remove it.")
    }
    let manager = FileManager.default
    // Match Film Studio's CoreUpdateLease. Active CLI sessions hold a shared lock.
    let folder = support.appending(path: "com.rxlab.film-workflow")
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    let lock = folder.appending(path: "filmstudio-update.lock")
    let fd = Darwin.open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { Darwin.close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      throw FilmStudioError.toolError("Film Studio CLI is in use. Finish active sessions and updates before uninstalling.")
    }
    try await verify()
    try Task.checkCancellation()

    // Only clean up a launcher pointing to this copy. The editor may own the same command.
    let destination = launcher.flatMap { try? manager.destinationOfSymbolicLink(atPath: $0.path) }
    let matches = launcher?.resolvingSymlinksInPath() == executable.resolvingSymlinksInPath()
    try moveToTrash(bundle)
    if matches, let launcher, let destination,
       (try? manager.destinationOfSymbolicLink(atPath: launcher.path)) == destination {
      do { try moveToTrash(launcher) }
      catch {
        throw FilmStudioError.toolError("Film Studio CLI was uninstalled, but the launcher at \(launcher.path) couldn’t be removed.")
      }
    }
  }

  private func command<T: Decodable & Sendable>(_ args: [String], as type: T.Type) async throws -> T {
    try await verify()
    return try await FilmProcess.run(executable, args, timeout: 600) { input, output in
      try input.close()
      let data = try output.readToEnd() ?? Data()
      if let packet = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
         let failure = packet["error"] as? [String: Any], let message = failure["message"] as? String {
        throw FilmStudioError.cliUnavailable(message)
      }
      return try JSONDecoder().decode(type, from: data)
    }
  }

  func install(progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
    guard #available(macOS 26.2, *) else {
      throw FilmStudioError.toolError("Film Studio CLI requires macOS 26.2 or later.")
    }
    let releases = URL(string: "https://github.com/rxtech-lab/film-workflow/releases/")!
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let (data, metadata) = try await session.data(from: releases.appending(path: "latest/download/filmstudio-core.json"))
    guard (metadata as? HTTPURLResponse)?.statusCode == 200 else {
      throw FilmStudioError.toolError("Couldn’t fetch the latest Film Studio CLI release.")
    }
    let release = try JSONDecoder().decode(Release.self, from: data)
    guard release.version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else {
      throw FilmStudioError.toolError("Invalid CLI release version.")
    }
    let url = releases.appending(path: "download/v\(release.version)/filmstudio-core-macos-arm64.zip")
    let (archive, response) = try await download(url, using: session, progress: progress)
    defer { try? FileManager.default.removeItem(at: archive) }
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw FilmStudioError.toolError("Couldn’t download Film Studio CLI \(release.version).")
    }
    progress("Verifying and installing Film Studio CLI \(release.version)…")
    return try await install(archive: archive, release: release)
  }

  private func download(_ url: URL, using session: URLSession,
                        progress: @escaping @Sendable (String) -> Void) async throws -> (URL, URLResponse) {
    let monitor = Task {
      let start = Date()
      while !Task.isCancelled {
        if let task = await session.allTasks.first, task.countOfBytesReceived > 0 {
          let written = task.countOfBytesReceived, expected = task.countOfBytesExpectedToReceive
          let amount = expected > 0 ? "\(written * 100 / expected)%" : written.formatted(.byteCount(style: .file))
          let rate = Int64(Double(written) / max(0.01, Date().timeIntervalSince(start)))
          progress("Downloading Film Studio CLI · \(amount) · \(rate.formatted(.byteCount(style: .file)))/s")
        }
        try await Task.sleep(for: .milliseconds(250))
      }
    }
    defer { monitor.cancel() }
    return try await session.download(from: url)
  }

  func install(archive: URL, release: Release) async throws -> String {
    let manager = FileManager.default
    guard !manager.fileExists(atPath: bundle.path) else {
      throw FilmStudioError.toolError("An installation already exists at \(bundle.path). Check it before installing again.")
    }
    // Pin the standalone release's Sparkle public key before extracting any files.
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: "OOJs50Q9V9lpqBgeRi0ow0YBdiAlmc9uJ3B9hABDsqQ=")!)
    guard key.isValidSignature(release.signature, for: try Data(contentsOf: archive, options: .mappedIfSafe)) else {
      throw FilmStudioError.toolError("The Film Studio CLI download failed signature verification.")
    }
    let parent = bundle.deletingLastPathComponent()
    try manager.createDirectory(at: parent, withIntermediateDirectories: true)
    let stage = parent.appending(path: ".filmstudio-\(UUID().uuidString)")
    try manager.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: stage) }
    try await FilmProcess.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", archive.path, stage.path]) { _, _ in () }
    let candidate = FilmStudioCLI(bundle: stage.appending(path: "FilmStudioCore.app"))
    guard try await candidate.version() == release.version else {
      throw FilmStudioError.toolError("The downloaded CLI version doesn’t match the release.")
    }
    try Task.checkCancellation()
    try manager.moveItem(at: candidate.bundle, to: bundle)
    return release.version
  }
}

/// Keep blocking pipe I/O off Swift's cooperative executor. A session owns one child,
/// with a bounded lifetime even when its caller is cancelled mid-render.
enum FilmProcess {
  static func run<T: Sendable>(_ url: URL, _ arguments: [String], timeout: TimeInterval = 60,
                               body: @escaping @Sendable (FileHandle, FileHandle) throws -> T) async throws -> T {
    let process = Process()
    process.executableURL = url
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("FLOWCY_") }
    let input = Pipe(), output = Pipe(), errors = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    let cancelled = Mutex(false)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            try process.run()
            let diagnostic = Mutex(Data())
            let drain = DispatchGroup()
            DispatchQueue.global().async(group: drain) {
              while true {
                let bytes = errors.fileHandleForReading.availableData
                if bytes.isEmpty { break }
                diagnostic.withLock { $0 = Data(($0 + bytes).suffix(8192)) }
              }
            }
            let timer = DispatchSource.makeTimerSource()
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { if process.isRunning { process.terminate() } }
            timer.resume()
            defer { timer.cancel() }
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            let result = Result {
              if cancelled.withLock({ $0 }) { throw CancellationError() }
              return try body(writer, output.fileHandleForReading)
            }
            try? writer.close()
            if case .failure = result, process.isRunning { process.terminate() }
            process.waitUntilExit()
            drain.wait()
            if cancelled.withLock({ $0 }) { throw CancellationError() }
            if case .failure(let error as FilmStudioError) = result { throw error }
            guard process.terminationStatus == 0 else {
              let data = diagnostic.withLock { $0 }
              let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
              let message = (envelope?["error"] as? [String: Any])?["message"] as? String
              throw FilmStudioError.cliUnavailable(message ?? "\(url.lastPathComponent) exited with status \(process.terminationStatus).")
            }
            continuation.resume(with: result)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    } onCancel: {
      cancelled.withLock { $0 = true }
      if process.isRunning { process.terminate() }
    }
  }
}
