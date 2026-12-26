import AppKit
import AVFoundation
import Foundation
import SwiftData
import Synchronization

// Minimal stubs for unrelated app globals referenced in compiled production files.
enum HumanizationEngine: String { case translateGemma }
enum AIDetectorEngine: String { case disabled }
struct TranslationModel { var id = "test"; static let `default` = TranslationModel() }
enum Keychain {
  static func set(_ value: String, account: String) {}
  static func get(account: String) -> String { "" }
  static func delete(account: String) {}
}
enum Prompts {
  static func clean(_ text: String) -> String { text.trimmed }
}

// MARK: - Test Doubles

/// In-memory workflow fixtures. The standalone CLI smoke test uses a real child process.
enum FilmFixture {
  static let film = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  static let projectCalls = Mutex([String]())
  static let videoCalls = Mutex(0)
  static let interruptVideo = Mutex(false)
  static func call(_ name: String, _ args: [String: any Sendable]) throws -> [String: Any] {
      var fields: [String: Any]
      switch name {
      case "models_list":
        precondition(args["capability"] as? String == "video")
        fields = ["models": [
          ["id": "cloud/action", "displayName": "Action", "creditsPerUnit": 2.5, "unit": "second"],
          ["id": "veo-3", "displayName": "Scenery", "isDefault": true]
        ]]
      case "video_generate":
        precondition(args["film"] as? String == "active" && args["footage_id"] as? String == "video-item")
        Self.videoCalls.withLock { $0 += 1 }
        if Self.interruptVideo.withLock({ $0 }) { throw FilmStudioError.cliUnavailable("Timed out") }
        fields = ["videoPath": "video.mp4", "sourceId": "video:take", "durationSeconds": 8,
                  "width": 720, "height": 1280, "model": "cloud/action"]
      case "film_create":
        precondition((args["name"] as? String)?.hasPrefix("FineText ") == true)
        Self.projectCalls.withLock { $0.append("create") }
        fields = ["id": "active", "name": "FineText", "path": Self.film.path]
      case "film_list":
        guard args["film"] as? String == "active" else {
          throw FilmStudioError.filmUnavailable(args["film"] as? String ?? "")
        }
        Self.projectCalls.withLock { $0.append("select") }
        fields = ["id": "active", "name": "FineText", "path": Self.film.path]
      case "footage_create":
        precondition(args["film"] as? String == "active")
        let kind = args["kind"] as! String
        precondition(["remotion", "narration", "music", "video"].contains(kind))
        fields = ["id": kind + "-item", "sourceId": kind + ":" + kind + "-item"]
      case "footage_update":
        fields = args["fields"] as! [String: Any]
        if args["footage_id"] as? String == "remotion-item" {
          precondition(fields["durationSeconds"] as? Int == 24 && fields["compositionWidth"] as? Int == 1080)
          precondition(fields["compositionHeight"] as? Int == 1920 && fields["compositionFps"] as? Int == 30)
          precondition(fields["prompt"] as? String == "Slow pan" && fields["text"] as? String == "Draft")
          precondition(fields["generationLocation"] == nil && fields["googleDuration"] == nil)
          let source = fields["compositionSource"] as! String
          precondition(source.contains("export const MyComposition"))
          precondition(!source.contains("{titles[index]}") && !source.contains("Draft"))
        } else if args["footage_id"] as? String == "video-item" {
          precondition(fields["googleModel"] as? String == "cloud/action")
          precondition(fields["generationLocation"] as? String == "cloud" && fields["googleDuration"] as? Int == 8)
          precondition(fields["googleAspectRatio"] as? String == "9:16" && fields["googleResolution"] as? String == "720p")
          precondition(fields["prompt"] as? String == "Slow pan\n\nDraft\n\nDo not add captions or subtitles.")
        } else if args["footage_id"] as? String == "narration-item" {
          let speakers = fields["speakers"] as! [[String: String]]
          let lines = fields["paragraphs"] as! [[String: String]]
          precondition(lines[0]["speakerId"] == speakers[0]["id"] && lines[0]["content"] == "Draft")
          if fields["provider"] as? String == "Azure" {
            precondition(speakers[0]["voice"] == "en-US-AvaMultilingualNeural")
            precondition(speakers[0]["azureVoice"] == speakers[0]["voice"])
          } else {
            precondition(speakers[0]["voice"] == nil && speakers[0]["azureVoice"] == nil)
          }
        }
      case "footage_get":
        precondition(args["footage_id"] as? String == "remotion-item")
        fields = ["compositionWidth": 1080, "compositionHeight": 1920]
      case "narration_generate", "music_generate":
        let kind = (args["footage_id"] as! String).split(separator: "-")[0]
        fields = ["audioPath": "audio.wav", "sourceId": String(kind) + ":take", "durationSeconds": 12]
      case "sequence_create":
        if args["width"] as? Int == 720 {
          precondition(args["height"] as? Int == 1280)
          fields = ["id": "model-sequence"]
          break
        }
        precondition(args["width"] as? Int == 1080 && args["height"] as? Int == 1920)
        fields = ["id": "sequence"]
      case "sequence_add_clip":
        let track = args["track"] as! String
        if args["sequence_id"] as? String == "model-sequence" {
          precondition(args["source_id"] as? String == (track == "V1" ? "video:take" : "narration:take"))
          precondition(args["duration"] as? Double == 8)
          fields = ["ok": true]
          break
        }
        let expected = ["V1": "remotion:remotion-item", "A1": "narration:take", "A2": "music:take"]
        precondition(args["source_id"] as? String == expected[track] && args["start"] as? Int == 0)
        precondition(args["duration"] as? Double == (track == "V1" ? 24 : 12))
        fields = ["ok": true]
      case "sequence_render":
        precondition(args["film"] as? String == "active" && ["sequence", "model-sequence"].contains(args["sequence_id"] as? String ?? ""))
        fields = ["path": Self.film.appending(path: "video.mp4").path, "duration": 24]
      default: preconditionFailure("Unexpected Film Studio request")
      }
      return fields
  }

  static func tool(_ name: String, _ args: [String: any Sendable]) throws -> [String: String] {
    try call(name, args).compactMapValues { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
  }
}

actor MockFilmStudioTransport: FilmStudioTransport {
  var requestedFilmIDs: [String] = []
  var statusCalls = 0
  var resumeCalls = 0
  var activeLocalRenders = 0
  var maxConcurrentLocalRenders = 0
  var tracks: [String] = []
  var motionSource: String?
  var musicPrompt: String?
  var musicModel: String?
  var speechProvider: String?
  var narrationDirection: String?
  var sequenceRates: [Int] = []
  let tempDir: URL
  init(tempDir: URL) { self.tempDir = tempDir }
  nonisolated func isInstalled() -> Bool { true }
  func models(for capability: FilmModelCapability, refresh: Bool) async throws -> [FilmGenerationModel] {
    if capability == .music {
      return ["piano", "orchestra"].map {
        FilmGenerationModel(id: $0, displayName: $0, provider: nil, creditsPerUnit: nil, unit: nil, isDefault: nil)
      }
    }
    let models = try FilmFixture.call("models_list", ["capability": "video"])["models"]!
    return try JSONDecoder().decode([FilmGenerationModel].self, from: JSONSerialization.data(withJSONObject: models))
  }

  func callTool(name: String, arguments: [String: any Sendable]) async throws -> [String: String] {
    if name == "film_list", let id = arguments["film"] as? String { requestedFilmIDs.append(id) }
    let fields = arguments["fields"] as? [String: any Sendable]
    if let prompt = fields?["promptText"] as? String {
      musicPrompt = prompt
      musicModel = fields?["subscriptionModel"] as? String
    }
    if fields?["sceneDescription"] != nil { speechProvider = fields?["provider"] as? String }
    if let direction = fields?["sceneDescription"] as? String { narrationDirection = direction }
    if let fps = arguments["fps"] as? Int { sequenceRates.append(fps) }
    switch name {
    case "remotion_take_screenshots": return [:]
    case "footage_create" where arguments["kind"] as? String == "image":
      return ["id": "image-item"]
    case "footage_update" where arguments["footage_id"] as? String == "image-item":
      return [:]
    case "image_generate":
      try Data([1]).write(to: FilmFixture.film.appending(path: "still.png"))
      return ["sourceId": "image:take", "imagePath": "still.png"]
    case "footage_update" where fields?["compositionFps"] as? Int == 24:
      precondition(fields?["compositionWidth"] as? Int == 720 && fields?["compositionHeight"] as? Int == 1280)
      motionSource = fields?["compositionSource"] as? String
      return [:]
    case "footage_get" where motionSource != nil:
      return ["compositionWidth": "720", "compositionHeight": "1280", "compositionFps": "24",
              "compositionSource": motionSource!]
    case "sequence_add_track":
      precondition(arguments["kind"] as? String == "video")
      return ["track_id": "V2"]
    case "sequence_create" where motionSource != nil:
      let short = arguments["fps"] as? Int == 24
      precondition(arguments["width"] as? Int == (short ? 720 : 1080))
      precondition(arguments["height"] as? Int == (short ? 1280 : 1920))
      return ["id": "sequence"]
    case "sequence_add_clip" where motionSource != nil && arguments["track"] as? String == "V2":
      precondition(arguments["source_id"] as? String == "remotion:remotion-item")
      // The 24s plan is pulled in to fit 12s of narration.
      precondition(arguments["duration"] as? Double == 15)
      tracks.append("V2")
      return [:]
    case "sequence_add_clip" where motionSource != nil && arguments["track"] as? String == "V1":
      let still = arguments["start"] as? Double == 2
      precondition(arguments["source_id"] as? String == (still ? "image:take" : "video:take"))
      precondition(still || arguments["start"] as? Double == 8)
      precondition(arguments["duration"] as? Double == 3)
      tracks.append("V1")
      return [:]
    case "film_list" where arguments["film"] as? String == "film_cloud_1":
      return ["id": "film_cloud_1", "path": tempDir.path]
    case "sequence_render":
      activeLocalRenders += 1
      maxConcurrentLocalRenders = max(maxConcurrentLocalRenders, activeLocalRenders)
      defer { activeLocalRenders -= 1 }
      try await Task.sleep(for: .milliseconds(50))
      var rendered = try FilmFixture.tool(name, arguments)
      if motionSource != nil { rendered["duration"] = "15" }
      return rendered
    case "video_job_status":
      statusCalls += 1
      return ["film_id": arguments["film_id"] as? String ?? "", "item_id": arguments["item_id"] as? String ?? "", "job_id": arguments["job_id"] as? String ?? "", "status": "interruptedResumable"]

    case "video_resume":
      resumeCalls += 1
      let file = tempDir.appending(path: "resumed_\(resumeCalls).mp4")
      try Data("resumed-mp4-bytes".utf8).write(to: file)
      return ["film_id": arguments["film_id"] as? String ?? "", "item_id": arguments["item_id"] as? String ?? "", "job_id": arguments["job_id"] as? String ?? "", "status": "completed", "path": file.path, "duration": "10"]

    default:
      if let track = arguments["track"] as? String { tracks.append(track) }
      return try FilmFixture.tool(name, arguments)
    }
  }
}

/// A Film Studio project with separate source and localized compositions.
actor AgentFilmTransport: FilmStudioTransport {
  let film: URL
  var generated: [String] = []
  /// Translated copies of a composition.
  var copies = 0
  var narrator: [String: String]?
  var clips: [String] = []
  var volume: Double?
  var compositions: [String: [String: String]] = [:]
  var checkedFrames: [ClosedRange<Int>] = []
  var reviewSamples: [[Int]] = []
  /// With separate IDs for every take, so a test can tell new music from a repeat.
  private var numbersTakes = false
  private var failTake: String?
  var scripts: [String] = []
  var musicPrompts: [String] = []
  var quieted: Set<String> = []
  var placed: [(source: String, start: Double, duration: Double)] = []
  private var musicSeconds = "30"
  private var failRender = false
  private var rejectSource = false
  private var rejectFrame = true
  private var ends: [String: Double] = [:]
  init(film: URL) { self.film = film }
  func setFailRender(_ value: Bool) { failRender = value }
  func setNumbersTakes(_ value: Bool) { numbersTakes = value }
  func setFailTake(_ value: String?) { failTake = value }
  func setRejectSource(_ value: Bool) { rejectSource = value }
  func setRejectFrame(_ value: Bool) { rejectFrame = value }
  nonisolated func isInstalled() -> Bool { true }
  func models(for capability: FilmModelCapability, refresh: Bool) async throws -> [FilmGenerationModel] { [] }
  func setVolume(_ volume: Double, of sourceID: String, sequence: String, film: String) async throws {
    precondition(sourceID.hasPrefix("music:take"))
    quieted.insert(sourceID)
    self.volume = volume
  }
  func callTool(name: String, arguments: [String: any Sendable]) async throws -> [String: String] {
    let id = arguments["footage_id"] as? String
    switch name {
    case "film_list", "film_create": return ["id": "film", "path": film.path]
    case "footage_create":
      let kind = arguments["kind"] as! String
      let item = (arguments["name"] as? String)?.contains("Spanish") == true ? "spanish" : "item"
      if item == "spanish" && kind == "remotion" { copies += 1 }
      return kind == "remotion" ? ["id": item, "sourceId": "remotion:" + item] : ["id": kind]
    case "footage_update":
      if let fields = arguments["fields"] as? [String: any Sendable] {
        if let line = (fields["paragraphs"] as? [[String: String]])?.first?["content"] { scripts.append(line) }
        if let prompt = fields["promptText"] as? String { musicPrompts.append(prompt) }
        if let length = fields["musicLength"] as? String { musicSeconds = length == "1:00" ? "60" : "30" }
      }
      if id == "narration", let fields = arguments["fields"] as? [String: any Sendable] {
        narrator = (fields["speakers"] as? [[String: String]])?.first
        return fields.compactMapValues { $0 as? String }
      }
      guard let id, id == "item" || id == "spanish" else { return [:] }
      for (key, value) in arguments["fields"] as! [String: any Sendable] { compositions[id, default: [:]][key] = "\(value)" }
      return [:]
    case "footage_get": return compositions[id!] ?? [:]
    case "remotion_take_screenshots":
      if let id, compositions[id]?["compositionSource"]?.contains("pathLength") == true {
        throw FilmStudioError.toolError("Composition Main, frame 0: JavaScript: Error: ms/unsupported-svg-attribute: pathLength")
      }
      if let first = arguments["first_frame"] as? Int, let last = arguments["last_frame"] as? Int {
        checkedFrames.append(first...last)
      }
      if rejectSource { throw FilmStudioError.toolError("Composition.tsx: unexpected token") }
      if let folder = arguments["output_dir"] as? String {
        let count = arguments["count"] as! Int
        let numbers = arguments["frame_numbers"] as? [Int]
        if let numbers { reviewSamples.append(numbers) }
        try MotionDesignTests.writeFrames(numbers ?? (0..<count).map { $0 * 100 }, to: folder)
      }
      return [:]
    case "narration_generate", "music_generate":
      let kind = name.replacingOccurrences(of: "_generate", with: "")
      let source = kind + ":take" + (numbersTakes ? "-\(generated.count { $0 == name } + 1)" : "")
      if source == failTake { throw FilmStudioError.toolError("Out of credits") }
      generated.append(name)
      return ["sourceId": source, "audioPath": "audio.wav", "durationSeconds": kind == "music" ? musicSeconds : numbersTakes ? "15" : "40"]
    case "sequence_create":
      ends = [:]
      return ["id": "sequence"]
    case "sequence_add_clip":
      let start = (arguments["start"] as? Double) ?? Double(arguments["start"] as! Int)
      let track = arguments["track"] as! String
      let snapped = (start * 30).rounded() / 30
      if snapped < ends[track, default: 0] - 0.0000001 { throw FilmStudioError.toolError("Invalid clip: overlap") }
      ends[track] = snapped + (arguments["duration"] as! Double)
      placed.append((arguments["source_id"] as! String, start, arguments["duration"] as! Double))
      clips.append("\(arguments["source_id"]!) \(Int(start))-\(Int(start + (arguments["duration"] as! Double)))")
      return [:]
    case "sequence_render":
      if failRender { throw FilmStudioError.toolError("Disk full") }
      // The test frames passed, but one frame of the full export fails.
      if rejectFrame { rejectFrame = false; throw FilmStudioError.toolError("Unsupported clip-path geometry") }
      return ["path": film.appending(path: "video.mp4").path, "duration": numbersTakes ? "\(ends["V1", default: 0])" : "41"]
    default: preconditionFailure("Unexpected \(name)")
    }
  }
}

actor MockStepExecutor: WorkflowStepExecutor {
  var slowStepID: UUID?
  func setSlowStep(_ id: UUID?) { slowStepID = id }

  var offlineStepID: UUID?
  func setOffline(_ id: UUID?) { offlineStepID = id }
  var executedStepIDs: [UUID] = []
  var failOnceStepID: UUID?
  var interruptCloudJobStepID: UUID?
  let sourceFileURL: URL

  init(sourceFileURL: URL) { self.sourceFileURL = sourceFileURL }

  func setFailOnce(_ id: UUID?) { failOnceStepID = id }
  func setInterruptCloud(_ id: UUID?) { interruptCloudJobStepID = id }

  func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
    executedStepIDs.append(input.step.id)
    if input.step.id == slowStepID {
      // Simulate a provider that returns a late success despite cancellation.
      try? await Task.sleep(for: .seconds(10))
      return StepExecutionOutput(text: "late reply")
    }
    if offlineStepID == input.step.id {
      throw FilmStudioError.cliUnavailable("Process exited")
    }
    if failOnceStepID == input.step.id {
      failOnceStepID = nil
      throw FilmStudioError.localRenderInterrupted(filmID: "f_local", itemID: "i_local", reason: "app quit")
    }
    if interruptCloudJobStepID == input.step.id {
      interruptCloudJobStepID = nil
      throw FilmStudioError.cloudTimeout(filmID: "f_cloud", itemID: "i_cloud", jobID: "job_42")
    }
    switch input.step.kind {
    case .factCheck:
      let refs = ResearchService.extractClaims(from: input.upstreamText).map { ResearchService.unavailable($0, "Test warning") }
      return StepExecutionOutput(state: .completed, text: input.upstreamText, references: refs)
    case .translate:
      let lang = input.step.targetLanguageCode ?? "ja"
      return StepExecutionOutput(state: .completed, text: "[\(lang.uppercased())] \(input.upstreamText)", costUSD: 0.002)
    case .rewrite:
      let branch = input.step.branchPlatform?.displayName ?? "Shared"
      return StepExecutionOutput(state: .completed, text: "[\(branch)] \(input.upstreamText)", costUSD: 0.001)
    case .generateImage:
      return StepExecutionOutput(
        state: .completed,
        text: input.upstreamText,
        mediaAssets: [
          GeneratedMediaPayload(
            kind: .image, title: "Hero.png", sourceURL: sourceFileURL, rawData: nil,
            fileExtension: "png", mimeType: "image/png", source: .filmStudio,
            durationSeconds: nil, filmStudioDocumentID: "film_1", filmStudioAssetID: "asset_1"
          )
        ]
      )
    default:
      return StepExecutionOutput(state: .completed, text: input.upstreamText)
    }
  }

  func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
    executedStepIDs.append(input.step.id)
    return StepExecutionOutput(state: .completed, text: input.upstreamText, externalFilmID: input.existingFilmID, externalItemID: input.existingItemID, externalJobID: input.existingJobID)
  }
}

struct FailingNetworkConnector: PublishingConnector {
  let platform: PublishingPlatform
  let mode: Mode
  enum Mode: Sendable { case networkDropAmbiguous, confirmedRejection, authExpired }

  var capabilities: ConnectorCapabilities {
    XPublishingConnector().capabilities
  }

  func validate(composition: PlatformCompositionSnapshot, mediaAssets: [MediaAssetSnapshot], account: PublishingAccountSnapshot?) -> [CompositionValidationIssue] { [] }

  func publish(composition: PlatformCompositionSnapshot, mediaAssets: [MediaAssetSnapshot], account: PublishingAccountSnapshot, idempotencyKey: String) async throws -> PublishOutcome {
    switch mode {
    case .networkDropAmbiguous:
      throw URLError(.networkConnectionLost)
    case .confirmedRejection:
      return PublishOutcome(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: "Validation rejected by server")
    case .authExpired:
      return PublishOutcome(state: .authorizationExpired, remotePostID: nil, remotePostURL: nil, errorMessage: "Token expired during upload")
    }
  }

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    PublishOutcome(state: .needsVerification, remotePostID: nil, remotePostURL: nil, errorMessage: "Still unconfirmed")
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double, account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    AnalyticsFetchOutcome(metrics: [:], periodKind: .cumulative, remoteStatus: .live, analyticsState: .unavailable, isProcessing: false, errorMessage: nil)
  }
}

final class EmailAPIProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, [String: String], Data))?
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    do {
      guard let handler = Self.handler else { throw URLError(.unknown) }
      let (status, headers, data) = try handler(request)
      let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }
}

actor SendCounter {
  var sent: [(to: [String], subject: String, body: String, accountID: UUID?)] = []
  func record(to: [String], subject: String, body: String, accountID: UUID?) {
    sent.append((to, subject, body, accountID))
  }
}

// MARK: - Main Test Runner

@main struct StudioWorkflowTests {
  @MainActor static func verifyEmailStepAndOAuth(in directory: URL) async throws {
    let ticket = UUID().uuidString
    let link = "finetext://account-connected?platform=gmail&state=current&ticket=" + ticket
    let accepted = try SocialOAuthService.ticket(from: URL(string: link)!, platform: .gmail, state: "current")
    precondition(accepted == ticket)
    for invalid in [link + "&state=other", link + "&ticket=other",
                    link.replacingOccurrences(of: "current", with: "stale"),
                    link.replacingOccurrences(of: "gmail", with: "outlook"),
                    link.replacingOccurrences(of: "account-connected", with: "oauth-callback"),
                    link.replacingOccurrences(of: "ticket=", with: "code=")] {
      do {
        _ = try SocialOAuthService.ticket(from: URL(string: invalid)!, platform: .gmail, state: "current")
        preconditionFailure("Must reject a callback for another session")
      } catch SocialOAuthError.providerError {}
    }

    // 2. Multi-account persistence, identity validation, and selection rules for Gmail & Outlook
    let url = directory.appending(path: "email-accounts.store")
    let store = StudioPersistence.makeContainer(url: url)
    precondition(store.health.isPersistent)
    let context = store.container.mainContext
    let workGmail = PublishingAccount(
      platform: .gmail, handle: "work@gmail.com", displayName: "Alex Work",
      alias: "Work", accountKind: "Gmail", remoteAccountID: "google-sub-1", isSimulated: false
    )
    let personalGmail = PublishingAccount(
      platform: .gmail, handle: "me@gmail.com", displayName: "Alex Personal",
      alias: "Personal", accountKind: "Gmail", remoteAccountID: "google-sub-2", isSimulated: false
    )
    let teamOutlook = PublishingAccount(
      platform: .outlook, handle: "team@outlook.com", displayName: "Team Mailbox",
      alias: "Team", accountKind: "Outlook", remoteAccountID: "ms-id-1", isSimulated: false
    )
    context.insert(workGmail)
    context.insert(personalGmail)
    context.insert(teamOutlook)
    try context.save()

    precondition(workGmail.analyticsPermission == .noAccess && workGmail.refreshPolicy == .off)
    precondition(workGmail.keychainAccessTokenKey != personalGmail.keychainAccessTokenKey)
    precondition(workGmail.keychainAccessTokenKey != teamOutlook.keychainAccessTokenKey)
    let sole = try EmailDeliveryService.resolveAccount(id: nil, in: [workGmail])
    precondition(sole.id == workGmail.id)
    do {
      _ = try EmailDeliveryService.resolveAccount(id: nil, in: [workGmail, personalGmail, teamOutlook])
      preconditionFailure("Unassigned step must not guess when multiple email accounts are connected")
    } catch EmailDeliveryError.ambiguousAccount {}
    do {
      _ = try EmailDeliveryService.resolveAccount(id: UUID(), in: [workGmail, teamOutlook])
      preconditionFailure("Missing explicit email account must fail")
    } catch EmailDeliveryError.accountUnavailable {}
    let explicitOutlook = try EmailDeliveryService.resolveAccount(id: teamOutlook.id, in: [workGmail, teamOutlook])
    precondition(explicitOutlook.id == teamOutlook.id)

    let dupGmail = OAuthAuthorizationResult(
      platform: .gmail, remoteAccountID: "google-sub-1", handle: "work@gmail.com",
      displayName: "Alex Work", accountKind: "Gmail",
      grantedScopes: ["https://www.googleapis.com/auth/gmail.send"],
      publishingPermission: .direct, analyticsPermission: .noAccess
    )
    try dupGmail.validateIdentity(in: [workGmail, personalGmail], renewing: workGmail)
    do {
      try dupGmail.validateIdentity(in: [workGmail, personalGmail])
      preconditionFailure("Duplicate Gmail account identity must be rejected")
    } catch SocialOAuthError.providerError {}

    // 3. Recipient validation, RFC 2822 MIME + RFC 2047 UTF-8 encoding, and Graph JSON payload
    let recipients = try EmailDeliveryService.parseRecipients("alice@example.com, ALICE@example.com; bob@example.org\n")
    precondition(recipients == ["alice@example.com", "bob@example.org"])
    do {
      _ = try EmailDeliveryService.parseRecipients("not-an-email")
      preconditionFailure("Invalid email must be rejected")
    } catch EmailDeliveryError.invalidRecipient {}

    let message = EmailMessage(
      to: ["alice@example.com"],
      cc: ["cc@example.com"],
      bcc: ["bcc@example.com"],
      subject: "Launch 🚀 発表",
      body: "Hello from FineText!\n日本語テスト"
    )
    let identity = try PostServer.identity(PublishingAccountSnapshot(workGmail))
    precondition(identity == ["platform": "gmail", "accountID": "google-sub-1"])
    let simulated = PublishingAccount(platform: .gmail, handle: "demo", displayName: "Demo", isSimulated: true)
    let receipt = try await EmailDeliveryService.send(message, account: PublishingAccountSnapshot(simulated))
    precondition(receipt.remoteMessageID.hasPrefix("sim_") && receipt.accountID == simulated.id)

    // 5. Workflow Send Email step: immediate send, resume idempotency, pause-before-sending, temporary storage block
    let counter = SendCounter()
    let emailExecutor = LiveWorkflowStepExecutor(
      textGenerator: { _, _ in ("Polished email update", "test", nil) },
      imageGenerator: { _, _, _ in nil },
      emailSender: { input in
        let msg = try EmailDeliveryService.buildMessage(for: input.step, draftTitle: input.draftTitle, body: input.upstreamText)
        await counter.record(to: msg.to, subject: msg.subject, body: msg.body, accountID: input.step.emailAccountID)
        return StepExecutionOutput(
          state: .completed,
          text: input.upstreamText,
          externalItemID: input.step.emailAccountID?.uuidString,
          externalJobID: "sent_\(UUID().uuidString.prefix(8))",
          modelID: "Gmail · work@gmail.com"
        )
      }
    )

    let engine = WorkflowExecutionEngine(context: context, executor: emailExecutor)
    let draft = ContentDraft(title: "Weekly Update", originalText: "Hello team, shipping today.", enabledPlatforms: [])
    context.insert(draft)

    var emailStep = WorkflowStepDefinition(
      kind: .sendEmail,
      orderIndex: 1,
      requiresReview: true,
      emailAccountID: workGmail.id,
      emailTo: "alice@example.com, bob@example.org",
      emailSubject: "Weekly Release Notes"
    )
    let fpBefore = emailStep.configurationFingerprint
    emailStep.emailAccountID = teamOutlook.id
    precondition(emailStep.configurationFingerprint != fpBefore)
    emailStep.emailAccountID = workGmail.id

    // Temporary storage must block sending email
    let blockedRun = try engine.createRun(for: draft, workflow: nil, baseSteps: [
      WorkflowStepDefinition(kind: .originalText, orderIndex: 0),
      WorkflowStepDefinition(kind: .sendEmail, orderIndex: 1, requiresReview: false, emailAccountID: workGmail.id, emailTo: "alice@example.com"),
    ])
    _ = try await engine.execute(run: blockedRun, originalText: draft.originalText, draftTitle: draft.title, storageHealth: .temporary(reason: "offline"))
    let countAfterBlocked = await counter.sent.count
    precondition(blockedRun.status == .failed && countAfterBlocked == 0)

    // Pause before sending -> approve -> send once -> resume does not duplicate
    let reviewRun = try engine.createRun(for: draft, workflow: nil, baseSteps: [
      WorkflowStepDefinition(kind: .originalText, orderIndex: 0),
      emailStep,
    ])
    _ = try await engine.execute(run: reviewRun, originalText: draft.originalText, draftTitle: draft.title, storageHealth: .persistent)
    let countBeforeApprove = await counter.sent.count
    precondition(reviewRun.status == .needsReview && reviewRun.result(for: emailStep.id)?.state == .needsReview)
    precondition(countBeforeApprove == 0, "Paused Send Email step must not send before approval")

    engine.approveEmailStep(in: reviewRun, stepID: emailStep.id)
    _ = try await engine.execute(run: reviewRun, originalText: draft.originalText, draftTitle: draft.title, storageHealth: .persistent)
    precondition(reviewRun.status == .completed && reviewRun.result(for: emailStep.id)?.state == .completed)
    precondition(reviewRun.result(for: emailStep.id)?.externalJobID != nil)
    let sentAfterApprove = await counter.sent
    precondition(sentAfterApprove.count == 1 && sentAfterApprove[0].subject == "Weekly Release Notes" && sentAfterApprove[0].accountID == workGmail.id)

    // Resuming completed run must NEVER send a second email
    _ = try await engine.execute(run: reviewRun, originalText: draft.originalText, draftTitle: draft.title, storageHealth: .persistent)
    let countAfterResume = await counter.sent.count
    precondition(countAfterResume == 1)
    let sourceID = reviewRun.activeSteps.first { $0.kind == .originalText }!.id
    try await engine.execute(run: reviewRun, originalText: "Changed", storageHealth: .persistent, scope: .step(sourceID))
    try await engine.execute(run: reviewRun, originalText: "Changed", storageHealth: .persistent)
    precondition(reviewRun.result(for: emailStep.id)?.state == .completed)
    try await engine.execute(run: reviewRun, originalText: "Changed", storageHealth: .persistent, scope: .step(emailStep.id))
    let afterExplicitRerun = await counter.sent.count
    precondition(afterExplicitRerun == 1 && reviewRun.status == .needsReview)
    reviewRun.result(for: emailStep.id)?.state = .needsVerification
    precondition(!reviewRun.canRerunStep(emailStep.id))

    print("PASS: Server OAuth callback, multi-account routing, simulated delivery and Send Email workflow step")
  }

  static func readRequestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
      let read = stream.read(&buffer, maxLength: buffer.count)
      if read <= 0 { break }
      data.append(buffer, count: read)
    }
    return data
  }

  @MainActor static func verifyRewritePresets() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let catalog = try PresetCatalog.decode(Data(contentsOf: root.appending(path: "FineText/Resources/presets.json")))
    for platform in PublishingPlatform.connectedPlatforms {
      let options = RewritePresets(platform: platform, presetID: nil, catalog: catalog)
      precondition(options.selected?.id == platform.defaultPresetID, "Missing preset for \(platform)")
      precondition(!options.choices.contains { $0.id == "grammar" })
    }
    let x = RewritePresets(platform: .x, presetID: "linkedin", catalog: catalog)
    precondition(x.selected?.id == "x" && x.defaultTone == .witty)
    precondition(Set(x.choices.map(\.id)) == ["x", "xThread", "xLongPost", "xReply"])
    let old = PresetCatalog(schemaVersion: 1, version: "old", items: [])
    let fallback = RewritePresets(platform: .threads, presetID: nil, catalog: old, bundled: catalog.entries)
    precondition(fallback.selected?.id == "threads")
    let executor = LiveWorkflowStepExecutor(rewritePresets: { step in
      RewritePresets(platform: step.branchPlatform, presetID: step.presetID, catalog: catalog,
                     preferredTone: { $0.id == "x" ? .casual : $0.defaultTone })
    }, textGenerator: { prompt, _ in (prompt, "mock", nil) }, imageGenerator: { _, _, _ in nil })
    func prompt(_ platform: PublishingPlatform?, _ id: String? = nil, tone: Tone? = nil,
                kind: StepKind = .rewrite, language: String? = nil) async throws -> String {
      let step = WorkflowStepDefinition(kind: kind, branchPlatform: platform, instructions: "Keep names",
                                        targetLanguageCode: language, toneRaw: tone?.rawValue, presetID: id)
      let input = StepExecutionInput(runID: UUID(), draftID: UUID(), originalText: "Source", upstreamText: "Draft",
                                     step: step, upstreamReferences: [], upstreamMediaIDs: [],
                                     existingFilmID: nil, existingItemID: nil, existingJobID: nil)
      return try await executor.execute(input).text
    }
    let post = try await prompt(.x)
    precondition(post.contains("at most 280 characters") && !post.contains("{{"))
    precondition(post.contains("Tone: casual") && post.contains("Keep names") && post.hasSuffix("Draft"))
    precondition(post.contains("same language as the original text"))
    let long = try await prompt(.x, "xLongPost", tone: .bold, language: "zh-HK")
    precondition(long.contains("Cantonese (Hong Kong) (zh-HK)") && !long.contains("same language as the original text"))
    precondition(long.contains("at most 25000 characters"))
    precondition(long.contains("may exceed 300 words") && long.contains("Tone: bold") && !long.contains("280"))
    var launch = StarterFlows.multilingualLaunchSteps().first { $0.kind == .rewrite && $0.branchPlatform == .x }!
    precondition(!launch.instructions.contains("280"))
    launch.instructions = "Summarize the update in a conversational tone under 280 characters."
    launch.selectRewritePreset("xLongPost")
    precondition(launch.presetID == "xLongPost" && !launch.instructions.contains("280"))
    launch.instructions = "Keep the first paragraph under 280 characters."
    launch.selectRewritePreset("xThread")
    precondition(launch.instructions == "Keep the first paragraph under 280 characters.")
    let offline = LiveWorkflowStepExecutor(textGenerator: { _, _ in throw APIError.empty },
                                            imageGenerator: { _, _, _ in nil })
    let source = String(repeating: "Example ", count: 60).trimmed
    let result = try await offline.execute(StepExecutionInput(
      runID: UUID(), draftID: UUID(), originalText: source, upstreamText: source,
      step: WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, presetID: "xLongPost"),
      upstreamReferences: [], upstreamMediaIDs: [], existingFilmID: nil, existingItemID: nil, existingJobID: nil
    ))
    precondition(result.modelID == "local-fallback" && result.text == source)
    let linkedIn = try await prompt(.linkedin, "x")
    precondition(linkedIn.contains("one-line hook") && linkedIn.contains("Tone: professional") && !linkedIn.contains("280"))
    let youtube = try await prompt(.youtube, "youtube")
    precondition(youtube.contains("YouTube video description"))
    let shared = try await prompt(nil)
    let narrative = try await prompt(.x, "x", kind: .generateNarrative)
    precondition(!shared.contains("guidelines:") && !narrative.contains("280"))
    print("PASS: Platform rewrite presets, template rendering, tone overrides and branch isolation")
  }

  @MainActor static func verifyCustomPlatforms(in directory: URL) async throws {
    let url = directory.appending(path: "custom-posts.store")
    let store = StudioPersistence.makeContainer(url: url)
    let context = store.container.mainContext
    let draft = ContentDraft(originalText: "Friday launch", enabledPlatforms: [.custom])
    context.insert(draft)
    let platform = CustomPlatform(name: "Bulletin", instruction: "Keep the day", symbol: "newspaper",
                                  tone: .professional, characterLimit: 80, variants: [
      .init(name: "Brief", instruction: "No hashtags", tone: .bold, characterLimit: 9),
      .init(name: "Digest", instruction: "Add an intro")
    ])
    let short = platform.choices[1]
    let long = platform.choices[2]
    var temporary = TemporaryBranchOverride(platform: .custom)
    temporary.customPlatform = platform
    temporary.presetID = short.presetID
    draft.temporaryBranches = [temporary]
    let temporarySteps = WorkflowExecutionEngine.effectiveSteps(from: [], enabledPlatforms: [.custom],
                                                               temporaryBranches: draft.temporaryBranches)
    precondition(temporarySteps.first?.customChoice == short)
    draft.temporaryBranches = []
    precondition(short.id != long.id && long.tone == .professional && long.characterLimit == 80)
    let item = RewriteItem(presetID: "message", tone: .natural, model: ModelRef(providerID: UUID(), modelID: "writer"))
    item.apply(short)
    precondition(item.defaultTone == .bold && item.characterLimit == 9 && item.platformSymbol == "newspaper")
    precondition(item.customPlatformInstruction?.contains("at most 9 characters") == true)
    var a = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .custom, presetID: short.presetID, wordLimit: 2)
    a.customPlatform = platform
    var b = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .custom, orderIndex: 1, presetID: long.presetID)
    b.customPlatform = platform
    b.publishURL = "https://example.org/post"
    var edited = a
    edited.customPlatform?.instruction = "Updated"
    precondition(edited.configurationFingerprint != a.configurationFingerprint)
    let steps = WorkflowGraphBuilder.addingComposePosts(to: [WorkflowStepDefinition(kind: .originalText),
                 WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.custom]), a, b])
    let executor = LiveWorkflowStepExecutor(textGenerator: { prompt, _ in
      precondition(prompt.contains("Keep the day") && prompt.contains("Friday launch"))
      if prompt.contains("Bulletin · Brief") {
        precondition(prompt.contains("Tone: bold") && prompt.contains("No hashtags") && prompt.contains("at most 9 characters"))
        return (prompt.contains("Previous attempt:") ? "Friday 🚀" : "Friday launch", "mock", nil)
      }
      precondition(prompt.contains("Bulletin · Digest") && prompt.contains("Tone: professional"))
      precondition(!prompt.contains("Previous attempt:") && !prompt.contains("No hashtags"))
      return ("Join us on Friday", "mock", nil)
    }, imageGenerator: { _, _, _ in nil })
    let engine = WorkflowExecutionEngine(context: context, executor: executor)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: steps)
    let posts = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(posts.count == 2 && run.frozenSteps == steps)
    let brief = posts.first { $0.rewrite(in: steps)?.id == a.id }!
    let digest = posts.first { $0.rewrite(in: steps)?.id == b.id }!
    precondition(brief.caption == "Friday 🚀" && brief.captionLimit == 9 && brief.isManual && brief.destinationSymbol == "newspaper")
    precondition(run.result(for: a.id)?.rewriteHistory?.attempts == ["Friday launch"])
    precondition(digest.caption == "Join us on Friday" && digest.captionLimit == 80 && digest.destinationName == long.name)
    try context.save()
    let reopened = StudioPersistence.makeContainer(url: url)
    let saved = try reopened.container.mainContext.fetch(FetchDescriptor<PlatformComposition>())
    precondition(saved.count == 2 && saved.allSatisfy { $0.customPlatform == platform })
    let service = PublishingService(context: context, registry: .live, mediaDirectory: directory)
    precondition(service.validate(composition: brief, mediaAssets: [], account: nil).isEmpty)
    let stubborn = LiveWorkflowStepExecutor(textGenerator: { _, _ in ("An overlong caption", "mock", nil) },
                                            imageGenerator: { _, _, _ in nil })
    var charactersOnly = a
    charactersOnly.wordLimit = nil
    let failed = try await stubborn.rewrite(charactersOnly, source: draft.originalText, original: draft.originalText, allowFallback: true)
    precondition(failed.state == .failed && failed.errorMessage?.contains("characters") == true)
    precondition(BrowserSharePlan.make(for: PlatformCompositionSnapshot(brief)) == nil)
    precondition(BrowserSharePlan.make(for: PlatformCompositionSnapshot(digest))?.url.absoluteString == b.publishURL)
    digest.caption = String(repeating: "a", count: 81)
    precondition(BrowserSharePlan.make(for: PlatformCompositionSnapshot(digest)) == nil)
    precondition(service.validate(composition: digest, mediaAssets: [], account: nil, forBrowserShare: true).first?.code == "length")
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .step(a.id))
    precondition(digest.caption.count == 81)
    print("PASS: Custom platform snapshots, independent variants, limits and manual delivery")
  }

  @MainActor static func verifyRewriteWordLimits(in directory: URL) async throws {
    precondition(RewriteWordLimit.count("One,\n two!  #three") == 3)
    precondition(RewriteWordLimit.count("今天我们一起去公园散步。") > 1)
    let storeURL = directory.appending(path: "rewrite-limits.store")
    let store = StudioPersistence.makeContainer(url: storeURL)
    let context = store.container.mainContext
    let draft = ContentDraft(originalText: "Original announcement", enabledPlatforms: [.x, .linkedin])
    context.insert(draft)
    let source = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: draft.enabledPlatforms)
    let prior = WorkflowStepDefinition(kind: .translate, branchPlatform: .x, targetLanguageCode: "en")
    let rewrite = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, orderIndex: 1,
                                         instructions: "Keep the date", targetLanguageCode: "en", wordLimit: 3)
    let sibling = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .linkedin, wordLimit: 8)
    let steps = WorkflowGraphBuilder.addingComposePosts(to: [source, split, prior, rewrite, sibling])
    var edited = rewrite
    edited.wordLimit = 4
    precondition(edited.configurationFingerprint != rewrite.configurationFingerprint)
    edited.wordLimit = 0
    do {
      _ = try WorkflowGraphValidator.topologicalOrder(steps: [edited], edges: [])
      preconditionFailure("Zero is not a valid word limit")
    } catch WorkflowValidationError.invalidWordLimit {}
    let temporary = TemporaryBranchOverride(platform: .threads, wordLimit: 7)
    let merged = WorkflowExecutionEngine.effectiveSteps(from: steps, enabledPlatforms: [.threads], temporaryBranches: [temporary])
    precondition(merged.last { $0.kind == .rewrite }?.wordLimit == 7 && merged.last?.kind == .composePost)

    let calls = Mutex([String]())
    let first = "First version is much too long."
    let second = "Second version still exceeds."
    let executor = LiveWorkflowStepExecutor(textGenerator: { prompt, _ in
      let attempt = calls.withLock { prompts in
        prompts.append(prompt)
        return prompts.filter { $0.hasPrefix("Rewrite the text for X.") }.count
      }
      if prompt.hasPrefix("Translate") { return ("Translated input", "translator", nil) }
      if prompt.hasPrefix("Rewrite the text for LinkedIn.") { return ("Independent sibling post", "writer", nil) }
      precondition(prompt.contains("at most 3 words") && prompt.contains("Keep the date") && prompt.contains("Translated input"))
      if attempt == 2 { precondition(prompt.contains(first) && prompt.contains("Original announcement")) }
      if attempt == 3 {
        precondition(prompt.contains(second) && !prompt.contains(first) && prompt.contains("Original announcement"))
      }
      return (attempt == 1 ? first : attempt == 2 ? second : "**Launch** is Friday.", "writer", 0.25)
    }, imageGenerator: { _, _, _ in nil })
    let engine = WorkflowExecutionEngine(context: context, executor: executor)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: steps)
    let posts = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let result = run.result(for: rewrite.id)!
    precondition(result.state == .completed && result.outputText == "Launch is Friday." && result.costUSD == 0.75)
    precondition(result.rewriteHistory?.attempts == [first, second] && result.rewriteHistory?.input == "Translated input")
    precondition(posts.count == 2 && posts.first { $0.platform == .x }?.caption == result.outputText)
    precondition(calls.withLock { $0.count } == 5, "Only Rewrite should repeat")
    let reopened = StudioPersistence.makeContainer(url: storeURL)
    let saved = try reopened.container.mainContext.fetch(FetchDescriptor<WorkflowRun>()).first!
    precondition(saved.frozenSteps == steps && saved.result(for: rewrite.id)?.rewriteHistory?.attempts == [first, second])
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .step(rewrite.id))
    precondition(result.rewriteHistory == nil && result.costUSD == 0.25)

    // Never fall back to the source or create an over-limit unnamed post, even after repeated misses.
    let stubborn = LiveWorkflowStepExecutor(textGenerator: { _, _ in (first, "writer", 1) },
                                            imageGenerator: { _, _, _ in nil })
    let blocked = WorkflowExecutionEngine(context: context, executor: stubborn)
    draft.enabledPlatforms = [.x]
    let limited = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, wordLimit: 2)
    let following = WorkflowStepDefinition(kind: .humanize, branchPlatform: .x, orderIndex: 1)
    let failedRun = try blocked.createRun(for: draft, workflow: nil, baseSteps: [source, split, limited, following])
    let unavailable = try await blocked.execute(run: failedRun, originalText: draft.originalText, storageHealth: .persistent)
    let failed = failedRun.result(for: limited.id)!
    precondition(unavailable.isEmpty && failed.state == .failed && failed.outputText.isEmpty)
    precondition(failed.rewriteHistory?.attempts.count == RewriteWordLimit.maxAttempts)
    precondition(failed.costUSD == Double(RewriteWordLimit.maxAttempts) && failedRun.result(for: following.id)?.state == .waiting)

    let interrupted = LiveWorkflowStepExecutor(textGenerator: { prompt, _ in
      if prompt.contains("Previous attempt:") { throw APIError.empty }
      return (first, "writer", 0.5)
    }, imageGenerator: { _, _, _ in nil })
    let error = try await interrupted.rewrite(limited, source: "Draft", original: "Draft", allowFallback: true)
    precondition(error.state == .failed && error.text.isEmpty && error.costUSD == 0.5 && error.modelID == "writer")
    let cancelled = LiveWorkflowStepExecutor(textGenerator: { prompt, _ in
      if prompt.contains("Previous attempt:") { throw CancellationError() }
      return (first, "writer", nil)
    }, imageGenerator: { _, _, _ in nil })
    do {
      _ = try await cancelled.rewrite(limited, source: "Draft", original: "Draft", allowFallback: true)
      preconditionFailure("Cancellation must stop retries")
    } catch is CancellationError {}
    print("PASS: rewrite limits, original and previous attempt context, saved history, branch isolation and bounded retries")
  }

  @MainActor static func testStepModels(in tempDir: URL) async throws {
    let text = ModelRef(providerID: UUID(), modelID: "writer")
    let image = ModelRef(providerID: UUID(), modelID: "illustrator")
    let kinds: [StepKind] = [.grammarFix, .webCheck, .newsCheck, .referenceCheck, .sourcePageCheck, .findReferences, .factCheck, .translate, .rewrite, .humanize, .generateNarrative]
    precondition(Set(StepKind.allCases.filter { $0.modelKind == .text }) == Set(kinds + [.translateVideo]))
    precondition(StepKind.allCases.filter { $0.modelKind == .image } == [.generateImage])
    var steps = kinds.map { WorkflowStepDefinition(kind: $0, modelRef: text) }
    steps.append(WorkflowStepDefinition(kind: .generateImage, branchPlatform: .x, modelRef: image))
    let version = WorkflowVersion(workflowID: UUID(), versionNumber: 1, steps: steps)
    let run = WorkflowRun(draftID: UUID(), workflowID: version.workflowID, workflowName: "Models",
                          workflowVersionNumber: 1, steps: version.steps, edges: [], enabledPlatforms: [.x])
    steps[0].modelRef = ModelRef(providerID: UUID(), modelID: text.modelID)
    precondition(version.steps[0].configurationFingerprint != steps[0].configurationFingerprint)
    steps[0].modelRef = nil
    version.steps = steps
    precondition(version.steps[0].modelRef == nil && run.frozenSteps[0].modelRef == text)

    func input(_ step: WorkflowStepDefinition) -> StepExecutionInput {
      StepExecutionInput(runID: UUID(), draftID: UUID(), originalText: "Draft", upstreamText: "Draft",
                         step: step, upstreamReferences: [VerifiedClaimPayload(claimText: "Draft", status: .needsReview, summary: "",
                         sourceTitle: "Test", sourceURL: "https://example.com", supportingPassage: "Example")], upstreamMediaIDs: [],
                         existingFilmID: nil, existingItemID: nil, existingJobID: nil)
    }
    let source = WritingSource(title: "Example", url: URL(string: "https://example.com")!, passage: "Example")
    let evidence = EvidenceClient(search: { _ in [source] }, page: { _ in source })
    let executor = LiveWorkflowStepExecutor(evidence: evidence, textGenerator: { prompt, ref in
      precondition(ref == text)
      let response = prompt.hasPrefix("Fact-check") ? #"[{"claim":"Draft","status":"needsReview","reason":"Check source"}]"#
        : prompt.hasPrefix("Plan searches") ? #"["Draft"]"# : "Draft"
      return (response, ref?.modelID, nil)
    }, imageGenerator: { _, _, ref in
      precondition(ref == image)
      return Data([1])
    })
    let unavailable = LiveWorkflowStepExecutor(evidence: evidence, textGenerator: { _, _ in throw APIError.empty },
                                                imageGenerator: { _, _, _ in nil })
    for step in run.frozenSteps {
      let output = try await executor.execute(input(step))
      precondition(output.modelID == step.modelRef?.modelID)
      if step.kind == .generateImage { precondition(output.mediaAssets.first?.rawData == Data([1])) }
      do {
        _ = try await unavailable.execute(input(step))
        preconditionFailure("An explicit model must not silently use a fallback")
      } catch APIError.empty {}
    }
    let automatic = try await unavailable.execute(input(WorkflowStepDefinition(kind: .rewrite)))
    precondition(automatic.modelID == "local-fallback")
    precondition(FilmStudioError.notInstalled.recovery == .install)
    precondition(FilmStudioError.authenticationRequired.recovery == .account)
    precondition(FilmStudioError.toolError("Film Studio returned no video").recovery == .inspectStep)
    let absent = FilmStudioCLI(bundle: tempDir.appending(path: "missing.app"))
    precondition(LiveFilmStudioTransport(cli: absent).flowcyBaseURL == "https://flowcy.dev")
    do {
      try await LiveFilmStudioTransport(cli: absent).checkConnection()
      preconditionFailure("An absent CLI must offer installation")
    } catch FilmStudioError.notInstalled {}
    try await testFilmCLI(in: tempDir)
    let package = FilmFixture.film
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: package) }
    for file in ["video.mp4", "audio.wav"] { try Data([1]).write(to: package.appending(path: file)) }
    let transport = MockFilmStudioTransport(tempDir: tempDir)
    let filmStudio = FilmStudioClient(transport: transport)
    try await filmStudio.checkConnection()
    precondition(FilmFixture.projectCalls.withLock { $0.isEmpty })
    let director = LiveWorkflowStepExecutor(filmStudio: filmStudio, textGenerator: { _, _ in preconditionFailure() },
                                            imageGenerator: { _, _, _ in preconditionFailure() })
    var video = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, instructions: "Slow pan",
                                       modelRef: text, durationSeconds: 24, aspectRatio: "9:16")
    video.generationLocation = .cloud
    let legacy = try JSONDecoder().decode(WorkflowStepDefinition.self, from: JSONEncoder().encode(video))
    precondition(legacy.videoMode == .remotion && legacy.kind.modelKind == nil)
    for mode in FilmStudioMode.allCases {
      video.filmStudioMode = mode
      let snapshot = WorkflowVersion(workflowID: UUID(), versionNumber: 1, steps: [video])
      precondition(snapshot.steps[0].videoMode == mode)
      let source = try FilmStudioComposition(step: video, text: "Draft").source()
      precondition(source.contains("<ThreeCanvas") == (mode != .remotion))
      precondition(source.contains("{titles[index]}") == (mode != .threeD))
      precondition(source.contains("COMPOSITION_DURATION_IN_FRAMES = 720"))
    }
    precondition(legacy.configurationFingerprint != video.configurationFingerprint)
    let store = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    let context = store.container.mainContext
    let engine = WorkflowExecutionEngine(context: context, executor: director, mediaDirectory: tempDir)
    let draft = ContentDraft(title: "Video", originalText: "Draft", enabledPlatforms: [.youtube])
    context.insert(draft)
    let final = WorkflowStepDefinition(kind: .compose, branchPlatform: .youtube, orderIndex: 3)
    let sequence = try engine.createRun(for: draft, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: [
      video, WorkflowStepDefinition(kind: .generateNarration, branchPlatform: .youtube, orderIndex: 1),
      WorkflowStepDefinition(kind: .generateMusic, branchPlatform: .youtube, orderIndex: 2), final
    ]))
    let posts = try await engine.execute(run: sequence, originalText: "Draft", storageHealth: .persistent)
    let assets = try context.fetch(FetchDescriptor<MediaAsset>())
    // Rendering confirms the staged project again, and never creates a second one.
    precondition(FilmFixture.projectCalls.withLock { $0 } == ["create", "select", "select", "select", "select"])
    let tracks = await transport.tracks
    precondition(tracks == ["V1", "V1", "A1", "A2"] && assets.count == 4)
    let export = assets.first { $0.kind == .renderedVideo }!
    precondition(posts.first?.mediaAssetIDs == [export.id] && posts.first?.caption == "Draft")
    precondition(sequence.result(for: final.id)?.outputMediaAssetIDs == [export.id])
    let movie = assets.first { $0.id == sequence.result(for: video.id)?.outputMediaAssetIDs.last }!
    precondition(movie.captionFiles(in: tempDir).map(\.pathExtension) == ["vtt", "srt"])
    let vtt = try String(contentsOf: movie.captionURL(in: tempDir, extension: "vtt"), encoding: .utf8)
    precondition(vtt == "WEBVTT\n\n00:00:00.000 --> 00:00:24.000\nDraft\n")
    let missingID = UUID().uuidString
    let replacement = try engine.createRun(for: draft, workflow: nil, baseSteps: [
      video, WorkflowStepDefinition(kind: .generateNarration, branchPlatform: .youtube, orderIndex: 1)
    ])
    replacement.result(for: video.id)!.externalFilmID = missingID
    replacement.result(for: video.id)!.state = .failed
    _ = try await engine.execute(run: replacement, originalText: "Draft", storageHealth: .persistent, scope: .failedOnly)
    let retriedIDs = await transport.requestedFilmIDs.suffix(3)
    precondition(Array(retriedIDs) == [missingID, "active", "active"])
    let generated = replacement.stepResults.filter { $0.stepKind.requiresFilmStudio }
    precondition(generated.count == 2 && generated.allSatisfy { $0.state == .completed && $0.externalFilmID == "active" })
    do {
      _ = try await filmStudio.checkAndResumeVideoJob(filmID: missingID, itemID: "item", jobID: "pending")
      preconditionFailure("An existing job must never move to a new project")
    } catch FilmStudioError.filmUnavailable(let id) { precondition(id == missingID) }
    let lost = FilmStudioClip(kind: .video, filmID: missingID, sourceID: "video:lost", duration: 8)
    do {
      _ = try await filmStudio.renderSequence(video: lost, audio: [], title: "Final")
      preconditionFailure("A final render needs the original project")
    } catch FilmStudioError.filmUnavailable(let id) { precondition(id == missingID) }
    precondition(FilmFixture.projectCalls.withLock { $0 } == ["create", "select", "select", "select", "select", "create", "select", "select"])
    print("PASS: missing film replacement, downstream reuse, strict job and clip targeting")
    try await verifyCaptionExport(in: tempDir, video: video, executor: director)
    let first = input(legacy)
    let second = input(video)
    async let v1 = director.execute(first)
    async let v2 = director.execute(second)
    _ = try await (v1, v2)
    let maxConcurrent = await transport.maxConcurrentLocalRenders
    precondition(maxConcurrent == 1)
    print("PASS: Film Studio automatic project creation and reopening, styles, legacy steps, serialized renders and YouTube narration, music and final export")
    var timed = video
    timed.videoLength = .auto
    let timer = LiveWorkflowStepExecutor(filmStudio: filmStudio, textGenerator: { prompt, ref in
      precondition(ref == text && prompt.contains("durationSeconds") && prompt.contains("Draft"))
      // The transport checks that the chosen 24 seconds reach Film Studio.
      return (prompt.contains("Problem:") ? #"{"durationSeconds":24}"# : #"{"durationSeconds":0}"#, "timer", 0.01)
    }, imageGenerator: { _, _, _ in preconditionFailure() })
    let timedResult = try await timer.execute(input(timed))
    precondition(timedResult.modelID == "timer" && timedResult.costUSD == 0.02)
    timed.agentMotion = true
    let silentFilm = AgentFilmTransport(film: FilmFixture.film)
    let designer = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: silentFilm), textGenerator: { prompt, _ in
      if prompt.contains("before any picture is made") {
        return (#"{"durationSeconds":73,"concept":"Paper city"}"#, "designer", nil)
      }
      precondition(prompt.contains("73s film") && prompt.contains("2190 frames") && prompt.contains("Paper city"))
      return (motionSample, "designer", nil)
    }, imageGenerator: { _, _, _ in preconditionFailure() })
    _ = try await designer.execute(input(timed))
    let silentClips = await silentFilm.clips
    precondition(silentClips.last == "remotion:item 0-73")
    print("PASS: automatic template timing retries invalid lengths and silent agent motion uses the chosen duration")
    try await verifyLengthFitsVoice(text: text)

    var cloud = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, instructions: "Slow pan",
                                       aspectRatio: "9:16", videoModelID: "cloud/action")
    let explicit = try await director.execute(input(cloud))
    precondition(explicit.mediaAssets.first?.captions?.contains("00:00:08,000\nDraft") == true)
    precondition(explicit.modelID == "cloud/action" && explicit.mediaAssets.first?.width == 720)
    let explicitConfig = cloud.configurationFingerprint
    cloud.videoModelID = WorkflowStepDefinition.agentVideoModel
    precondition(explicitConfig != cloud.configurationFingerprint)
    let chooser = LiveWorkflowStepExecutor(filmStudio: filmStudio, textGenerator: { prompt, _ in
      precondition(prompt.contains("Action") && prompt.contains("Scenery") && prompt.contains("Slow pan"))
      return ("cloud/action\n", "chooser", nil)
    }, imageGenerator: { _, _, _ in preconditionFailure() })
    let modelEngine = WorkflowExecutionEngine(context: context, executor: chooser, mediaDirectory: tempDir)
    let modelRun = try modelEngine.createRun(for: draft, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: [
      cloud, WorkflowStepDefinition(kind: .generateNarration, branchPlatform: .youtube, orderIndex: 1), final
    ]))
    let modelPosts = try await modelEngine.execute(run: modelRun, originalText: "Draft", storageHealth: .persistent)
    precondition(modelRun.result(for: cloud.id)?.generationLocation == .cloud)
    precondition(modelRun.result(for: cloud.id)?.modelID == "cloud/action")
    precondition(modelRun.status == .completed && modelPosts.first?.mediaAssetIDs.count == 1)
    precondition(modelPosts.first?.mediaAssetIDs == modelRun.result(for: final.id)?.outputMediaAssetIDs)
    let invalid = LiveWorkflowStepExecutor(filmStudio: filmStudio, textGenerator: { _, _ in ("invented", nil, nil) },
                                           imageGenerator: { _, _, _ in preconditionFailure() })
    for id in ["auto", "unknown", "veo-3"] {
      var bad = cloud
      bad.videoModelID = id
      if id == "veo-3" { bad.durationSeconds = 15 }
      do {
        _ = try await invalid.execute(input(bad))
        preconditionFailure("Invalid video selection must stop before generation")
      } catch FilmStudioError.toolError {}
    }
    precondition(FilmFixture.videoCalls.withLock { $0 } == 2)
    FilmFixture.interruptVideo.withLock { $0 = true }
    let interrupted = try modelEngine.createRun(for: draft, workflow: nil, baseSteps: [cloud])
    _ = try await modelEngine.execute(run: interrupted, originalText: "Draft", storageHealth: .persistent)
    precondition(interrupted.result(for: cloud.id)?.state == .interrupted)
    precondition(interrupted.result(for: cloud.id)?.externalItemID == "video-item")
    precondition(interrupted.result(for: cloud.id)?.modelID == "cloud/action")
    _ = try await modelEngine.execute(run: interrupted, originalText: "Draft", storageHealth: .persistent)
    precondition(interrupted.result(for: cloud.id)?.state == .completed)
    precondition(interrupted.result(for: cloud.id)?.externalJobID == nil)
    let resumed = try context.fetch(FetchDescriptor<MediaAsset>()).first { $0.runID == interrupted.id }
    precondition(resumed?.captionFiles(in: tempDir).count == 2)
    precondition(FilmFixture.videoCalls.withLock { $0 } == 3)
    FilmFixture.interruptVideo.withLock { $0 = false }
    print("PASS: catalog, pinned and agent-selected video, narration, invalid choices and resume without resubmission")
    var music = WorkflowStepDefinition(kind: .generateMusic, instructions: "Quiet strings")
    let original = music.configurationFingerprint
    music.musicModelID = "piano"
    let pinned = try await director.execute(input(music))
    let actual = await transport.musicModel
    precondition(actual == "piano" && pinned.modelID == actual && original != music.configurationFingerprint)
    let frozen = WorkflowVersion(workflowID: UUID(), versionNumber: 1, steps: [music])
    music.musicModelID = "auto"
    precondition(frozen.steps[0].musicModelID == "piano" && frozen.steps[0].configurationFingerprint != music.configurationFingerprint)
    let selection = LiveWorkflowStepExecutor(filmStudio: filmStudio, narrativeModels: {
      [NarrativeModel(ref: ModelRef(providerID: UUID(), modelID: "other"), name: "Other"),
       NarrativeModel(ref: text, name: "Writer")]
    }, textGenerator: { prompt, ref in
      if ref == text { return ("A script", "writer", 0.2) }
      precondition(ref == nil && prompt.contains("Draft"))
      if prompt.contains("Quiet strings") { return ("orchestra", "chooser", 0.1) }
      if prompt.contains("Gemini") { return ("Azure", "chooser", 0.1) }
      precondition(prompt.contains("Writer") && !prompt.contains(text.providerID.uuidString))
      return ("2", "chooser", 0.1)
    }, imageGenerator: { _, _, _ in preconditionFailure() })
    let score = try await selection.execute(input(music))
    let chosen = await transport.musicModel
    precondition(chosen == "orchestra" && score.modelID == chosen && score.costUSD == 0.1)
    var chooserOnly = music
    chooserOnly.directAudioWithAgent = false
    chooserOnly.modelRef = text
    let customChooser = LiveWorkflowStepExecutor(filmStudio: filmStudio, textGenerator: { prompt, ref in
      precondition(ref == text && prompt.contains("orchestra"))
      return ("piano", "chooser", nil)
    }, imageGenerator: { _, _, _ in preconditionFailure() })
    _ = try await customChooser.execute(input(chooserOnly))
    let unchanged = await transport.musicPrompt
    precondition(unchanged == "Quiet strings")
    var voice = WorkflowStepDefinition(kind: .generateAudio)
    voice.speechProvider = "auto"
    _ = try await selection.execute(input(voice))
    let spoken = await transport.speechProvider
    precondition(spoken == "Azure")
    voice.speechProvider = "Gemini"
    _ = try await director.execute(input(voice))
    let gemini = await transport.speechProvider
    precondition(gemini == "Gemini")
    voice.audioIsMusic = true
    voice.musicModelID = "piano"
    let switched = try await director.execute(input(voice))
    precondition(switched.modelID == "piano")
    var script = WorkflowStepDefinition(kind: .generateNarrative)
    script.agentChoosesNarrative = true
    let written = try await selection.execute(input(script))
    precondition(written.text == "A script" && written.modelID == "writer")
    let calls = FilmFixture.projectCalls.withLock { $0.count }
    do {
      _ = try await invalid.execute(input(music))
      preconditionFailure("Unknown agent selection must stop before creating footage")
    } catch FilmStudioError.toolError {}
    music.musicModelID = "removed"
    do {
      _ = try await director.execute(input(music))
      preconditionFailure("Removed models must not be substituted")
    } catch WorkflowEngineError.modelUnavailable {}
    precondition(FilmFixture.projectCalls.withLock { $0.count } == calls)
    print("PASS: music catalog and pinned models, speech provider, agent-selected writer and invalid selection checks")
    try await verifyMotionAndAudio(tempDir: tempDir, text: text)
    print("PASS: per-step model selection, frozen versions, provider changes and fallback policy")
  }

  @MainActor static func verifyMotionAndAudio(tempDir: URL, text: ModelRef) async throws {
    let plan = """
    Here is the film.
    ```tsx
    \(motionSample)
    ```
    ```json
    {"cuts":[{"index":0,"start":2,"end":5},{"index":1,"start":8,"end":11}]}
    ```
    """
    let transport = MockFilmStudioTransport(tempDir: tempDir)
    let executor = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport),
      textGenerator: { prompt, ref in
        precondition(ref == text && prompt.contains("Draft"))
        if prompt.contains("before any picture is made") {
          precondition(prompt.contains("existing narration lasts 12.0s"))
          return (#"{"durationSeconds":24}"#, "director", 0.01)
        }
        if prompt.contains("motion graphics") {
          precondition(prompt.contains("0: image") && prompt.contains("1: video") && prompt.contains("720x1280"))
          return (plan, "director", 0.02)
        }
        return (prompt.contains("instrumental") ? "Piano" : "Softly", "director", 0.01)
      }, imageGenerator: { _, _, _ in preconditionFailure("Explicit Film Studio image bypasses other providers") })
    var still = WorkflowStepDefinition(kind: .generateImage, branchPlatform: .youtube)
    still.filmStudioImage = true
    let speech = WorkflowStepDefinition(kind: .generateAudio, branchPlatform: .youtube, orderIndex: 1, modelRef: text)
    var score = WorkflowStepDefinition(kind: .generateAudio, branchPlatform: .youtube, orderIndex: 2, modelRef: text)
    score.audioIsMusic = true
    let shot = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, orderIndex: 3,
      instructions: "Slow pan", aspectRatio: "9:16", videoModelID: "cloud/action")
    var motion = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, orderIndex: 4,
      modelRef: text, durationSeconds: 24, aspectRatio: "9:16")
    let original = motion.configurationFingerprint
    motion.agentMotion = true
    precondition(original != motion.configurationFingerprint)
    motion.renderSettings = FilmRenderSettings(shortEdge: 720, fps: 24, exportCaptions: true)
    var compose = WorkflowStepDefinition(kind: .compose, branchPlatform: .youtube, orderIndex: 5)
    compose.renderSettings = FilmRenderSettings(shortEdge: 1080, fps: 60)
    let store = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    let context = store.container.mainContext
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: tempDir)
    let draft = ContentDraft(title: "Motion", originalText: "Draft", enabledPlatforms: [.youtube])
    context.insert(draft)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: [still, speech, score, shot, motion, compose]))
    let posts = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent)
    precondition(run.status == .completed && run.result(for: motion.id)?.modelID == "director")
    let tracks = await transport.tracks
    let rates = await transport.sequenceRates
    let music = await transport.musicPrompt
    let narration = await transport.narrationDirection
    let source = await transport.motionSource ?? ""
    precondition(music == "Piano" && narration == "Softly")
    precondition(tracks == ["V2", "A1", "A2", "V1", "V1", "V2", "A1", "A2", "V1", "V1"] && rates == [24, 60])
    precondition(source.contains("COMPOSITION_DURATION_IN_FRAMES = 360") && source.contains("Open"))
    let assets = try context.fetch(FetchDescriptor<MediaAsset>())
    let other = run.result(for: motion.id)!.inspectorMedia(from: assets).other
    precondition(Set(other.map(\.kind)) == [.image, .video])
    precondition(run.result(for: score.id)!.inspectorMedia(from: assets).other.contains { $0.kind == .music })
    precondition(run.result(for: speech.id)!.inspectorMedia(from: assets).other.contains { $0.kind == .narration })
    let videos = assets.filter { $0.kind.isVideoCompatible && $0.filmStudioAssetID != "video:take" }
    precondition(videos.count == 2 && posts.first?.mediaAssetIDs == [videos.first { $0.kind == .renderedVideo }!.id])
    for asset in videos {
      let srt = try String(contentsOf: asset.captionURL(in: tempDir), encoding: .utf8)
      precondition(srt.contains("00:00:00,000 --> 00:00:12,000\nDraft"))
    }
    var composition = try FilmStudioComposition(step: motion, text: "Draft")
    try composition.applySource(plan, visuals: [])
    precondition(composition.cuts.isEmpty)
    let hostile = ["fetch('https://example.com')", "eval('1')", "Math.random()", "<Img src=\"/etc/passwd\" />",
                   "staticFile('a.png')", "window.location", "<ThreeCanvas width={1} height={1} />\nimport {ThreeCanvas} from '@remotion/three';"]
    for bad in ["arbitrary code", "import fs from 'fs';\n" + motionSample, motionSample.replacingOccurrences(of: "MyComposition", with: "Other")]
      + hostile.map({ motionSample + "\n" + $0 }) {
      do {
        try composition.applySource(bad, visuals: [])
        preconditionFailure("Unsupported code must not reach Film Studio: \(bad.suffix(60))")
      } catch FilmStudioError.invalidComposition {}
    }
    let still3D = FilmStudioClip(kind: .image, filmID: "active", sourceID: "image:take", duration: nil)
    for bad in [motionSample, plan] {
      do {
        try composition.applySource(bad, visuals: [still3D])
        preconditionFailure("Missing or unknown cutaways must not render")
      } catch FilmStudioError.invalidComposition {}
    }
    motion.motion3D = true
    var deep = try FilmStudioComposition(step: motion, text: "Draft")
    do {
      try deep.applySource(motionSample, visuals: [])
      preconditionFailure("A 3D film needs a 3D scene")
    } catch FilmStudioError.invalidComposition {}
    let saved = try MotionSource.assemble(motionSample, width: 1, height: 2, fps: 3, seconds: 4, cuts: [])
    precondition(saved.contains("COMPOSITION_DURATION_IN_FRAMES = 12;") && MotionSource.body(saved).trimmed == motionSample.trimmed)
    let trimmed = try FilmCaptions.srt(script: "One. Two.", duration: 10, trim: 6)
    precondition(trimmed.contains("00:00:05,000 --> 00:00:06,000\nTwo."))
    print("PASS: agent motion, Film Studio cutaways, audio direction, render overrides and SRT inheritance")
    try await verifyVideoLengths()
    try await verifyFrameGrid()
    try verifyMotionRevisions()
    try await verifyAgentFilm(tempDir: tempDir, text: text)
    try await MotionDesignTests.verify(tempDir: tempDir, text: text)
    try await VideoTranslationTests.verify()
    try await SoundtrackTests.verify(tempDir: tempDir, text: text)
    try await FilmLockTests.verify(tempDir: tempDir)
    try await verifyVideoTranslation(tempDir: tempDir, text: text)
  }

  /// The planner guesses the length before anything is recorded. A wrong guess must not leave a silent tail.
  @MainActor static func verifyLengthFitsVoice(text: ModelRef) async throws {
    // The recorded take lasts 40s. The earlier step's voice lasts 52.4s.
    let earlier = FilmStudioClip(kind: .narration, filmID: "film",
      parts: [FilmTrackPart(source: "narration:take", start: 0, duration: 52.4, length: 52.4, text: "Draft", fileURL: nil)], brief: "Draft")
    for (planned, voice, seconds) in [(600, nil, 43), (20, nil, 41), (42, nil, 42), (600, earlier, 56), (20, earlier, 54)] as [(Int, FilmStudioClip?, Int)] {
      let transport = AgentFilmTransport(film: FilmFixture.film)
      await transport.setRejectFrame(false)
      let executor = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport), textGenerator: { prompt, _ in
        if prompt.contains("before any picture is made") {
          precondition(prompt.contains("existing narration lasts 52.4s") == (voice != nil))
          return (#"{"concept":"Paper city","durationSeconds":\#(planned),"narration":"First line.","voice":"Calm","music":"Piano"}"#, "director", nil)
        }
        precondition(prompt.contains("\(seconds)s film"), "The picture must be designed for the final length")
        return (motionSample, "director", nil)
      }, imageGenerator: { _, _, _ in nil })
      var step = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, modelRef: text, aspectRatio: "16:9")
      step.videoLength = .auto
      step.agentMotion = true
      step.motionNarration = voice == nil
      step.motionMusic = true
      _ = try await executor.execute(StepExecutionInput(runID: UUID(), draftID: UUID(), originalText: "Draft", upstreamText: "Draft",
        step: step, upstreamReferences: [], upstreamMediaIDs: [], filmClips: voice.map { [$0] } ?? [],
        existingFilmID: voice?.filmID, existingItemID: nil, existingJobID: nil))
      let clips = await transport.clips
      precondition(clips.contains("remotion:item 0-\(seconds)"), "Planned \(planned)s, got \(clips)")
    }
    print("PASS: film length stays close to recorded or existing narration")
  }

  static func verifyVideoLengths() async throws {
    precondition(VideoLength.allCases == [.short, .medium, .long, .auto, .custom])
    var selection = WorkflowStepDefinition(kind: .generateVideo)
    precondition(selection.videoLength == .short)
    for (length, seconds) in [(VideoLength.short, 30), (.medium, 90), (.long, 300)] {
      selection.videoLength = length
      precondition(selection.videoLength == length && selection.videoSeconds == seconds)
      let composition = try FilmStudioComposition(step: selection, text: "Preset")
      precondition(composition.seconds == seconds)
    }
    let fixed = selection.configurationFingerprint
    selection.videoLength = .auto
    precondition(selection.configurationFingerprint != fixed && selection.durationSeconds == nil)
    let snapshot = try JSONDecoder().decode(WorkflowStepDefinition.self, from: JSONEncoder().encode(selection))
    precondition(snapshot.videoLength == .auto)
    selection.videoLength = .custom
    selection.durationSeconds = 90
    let custom = try JSONDecoder().decode(WorkflowStepDefinition.self, from: JSONEncoder().encode(selection))
    precondition(custom.videoLength == .custom && custom.videoSeconds == 90)
    var flexible = custom
    flexible.agentMotion = true
    var preset = flexible
    preset.videoLength = .medium
    precondition(flexible.configurationFingerprint != preset.configurationFingerprint)
    flexible.durationSeconds = 420
    var timed = try FilmStudioComposition(step: flexible, text: "Natural pacing")
    try timed.applyPlannedLength(FilmProductionPlan(durationSeconds: 426))
    precondition(timed.seconds == 426)
    try timed.fit(narration: 387.2)
    precondition(timed.seconds == 397 && timed.sectionCount == 9 && flexible.videoSeconds == 420)
    try timed.fit(narration: 429.1)
    precondition(timed.seconds == 431)
    // A planned ending close to the voice stays as it is.
    try timed.applyPlannedLength(FilmProductionPlan(durationSeconds: 435))
    try timed.fit(narration: 429.1)
    precondition(timed.seconds == 435)
    let request = timed.productionPrompt(narration: true, music: false, length: .custom)
    precondition(request.contains("flexible target") && !request.contains("at most"))
    for seconds in [10, 15, 60] {
      let legacy = WorkflowStepDefinition(kind: .generateVideo, durationSeconds: seconds)
      precondition(legacy.videoLength == .custom && legacy.videoSeconds == seconds)
    }
    for (input, expected) in [("1", 1), ("301", 301), ("12:34", 754), ("65:00", 3900),
                              ("1:02:03", 3723), ("25:00:00", 90000)] {
      precondition(VideoLength.parse(input) == expected)
      precondition(VideoLength.parse(VideoLength.formatted(expected)) == expected)
    }
    for bad in ["", "0", "-1", "0:00", "1:60", "1:60:00", "1::5", "2:", "1.5", "a", "1:2:3:4", String(Int.max)] {
      precondition(VideoLength.parse(bad) == nil)
    }
    var step = WorkflowStepDefinition(kind: .generateVideo, durationSeconds: 3723)
    precondition(step.supportsVideoDuration && step.videoLength == .custom)
    let template = try FilmStudioComposition(step: step, text: "Long film")
    let source = try template.source()
    precondition(source.contains("COMPOSITION_DURATION_IN_FRAMES = 111690;"))
    step.agentMotion = true
    step.durationSeconds = 300
    var film = try FilmStudioComposition(step: step, text: "Long film")
    try film.fit(narration: 611.3)
    precondition(film.seconds == 613)
    try film.applySource(motionSample, visuals: [])
    let client = FilmStudioClient(transport: AgentFilmTransport(film: FilmFixture.film))
    let clip = try await client.stage(film, filmID: nil)
    let original = try await client.composition(clip)
    precondition(original.seconds == 613)
    try await client.save(motionSample, seconds: 3723, allows3D: false, in: original, visuals: [])
    let revised = try await client.composition(clip)
    precondition(revised.seconds == 3723 && revised.source.contains("COMPOSITION_DURATION_IN_FRAMES = 111690;"))
    let captions = try FilmCaptions.srt(script: "End", duration: 90000, trim: 90000)
    precondition(captions.contains("25:00:00,000"))
    for bad in [0, -1, Int.max] {
      step.durationSeconds = bad
      precondition(!step.supportsVideoDuration)
      precondition((try? FilmStudioComposition(step: step, text: "Invalid")) == nil)
    }
    step.videoModelID = WorkflowStepDefinition.agentVideoModel
    step.durationSeconds = 301
    precondition(!step.supportsVideoDuration)
    print("PASS: custom durations, extended narration, long composition edits and captions")
  }

  static func verifyMotionRevisions() throws {
    func edit(_ old: String, _ new: String) -> String { "<<<<<<< SEARCH\n\(old)\n=======\n\(new)\n>>>>>>> REPLACE" }
    let file = "```tsx\nimport a;\n  one\n  two\n  two\n```\n```json\n{\"cuts\":[]}\n```"
    let revised = try MotionSource.revise(file, with: "Fixed:\n```\n" + edit("  one", "  1\n  1b") + "\n" + edit("  1b\n  two", "") + "\n```")
    precondition(revised == file.replacingOccurrences(of: "  one\n  two", with: "  1\n"))
    let cuts = try MotionSource.revise(file, with: edit(#"{"cuts":[]}"#, #"{"cuts":[1]}"#).replacingOccurrences(of: "\n", with: "\r\n"))
    precondition(cuts.contains(#"{"cuts":[1]}"#))
    let whole = try MotionSource.revise(file, with: "import whole;")
    precondition(whole == "import whole;")
    for bad in [edit("  two", "x"), edit("missing", "x"), edit("", "x"), "<<<<<<< SEARCH\n  one\n=======\n1"] {
      do {
        _ = try MotionSource.revise(file, with: bad)
        preconditionFailure("An ambiguous or incomplete edit must be reported")
      } catch FilmStudioError.invalidComposition {}
    }
    let trace = "frame 0: Error: ms/unsupported-svg-value: use hex\nSp@motionswift:bundle:1:13667\nmap@[native code]\n@motionswift:runtime:1"
    precondition(MotionSource.problem(trace) == "frame 0: Error: ms/unsupported-svg-value: use hex")
    print("PASS: animation fixes are edits to the existing file")
  }

  /// Film Studio rounds each start to a frame, keeps the duration and allows no overlap.
  static func verifyFrameGrid() async throws {
    func check(_ spans: [(start: Double, duration: Double)], fps: Int) {
      let frame = 1 / Double(fps)
      var end = 0.0
      for span in spans {
        let start = (span.start / frame).rounded() * frame
        precondition(span.duration > 0 && start >= end, "Clips overlap at \(start) with \(fps) fps")
        precondition(start - end < 0.0001, "Gap before \(start)")
        end = start + span.duration
      }
    }
    for fps in [24, 25, 30, 50, 60] {
      let grid = FilmFrameGrid(fps: fps)
      for length in [1, 30, 30.72, 58.7755, 59.99, 60.013, 61.388] {
        for total in [20.0, 60, 61, 420, 3723] {
          let spans = grid.loops(of: length, through: total)
          check(spans, fps: fps)
          let end = spans.last!.start + spans.last!.duration
          precondition(end <= total && total - end <= 0.11, "The score must reach the end")
          precondition(spans.allSatisfy { $0.duration <= length + 0.000000001 })
        }
      }
      // Cutaways the agent placed back to back between frames.
      let times = [0.0, 1.013, 2.987, 3.3333, 7.0049]
      check(zip(times, times.dropFirst()).map { grid.span(from: $0, to: $1)! }, fps: fps)
      precondition(grid.span(from: 1, to: 1.001) == nil)
      precondition(grid.loops(of: 0.5, through: 10).isEmpty)
    }

    // The same rule through the client: a long film over a score that isn't a whole number of frames.
    let step = WorkflowStepDefinition(kind: .generateVideo, durationSeconds: 420, aspectRatio: "16:9")
    let composition = try FilmStudioComposition(step: step, text: "Long film")
    let transport = AgentFilmTransport(film: FilmFixture.film)
    await transport.setRejectFrame(false)
    let client = FilmStudioClient(transport: transport)
    let video = try await client.stage(composition, filmID: nil)
    let score = FilmStudioClip(kind: .music, filmID: video.filmID, sourceID: "music:take", duration: 61.388, loops: true)
    _ = try await client.render(composition, video: video, audio: [score])
    let clips = await transport.clips
    precondition(clips.filter { $0.hasPrefix("music:") }.count == 7)
    print("PASS: looped scores and cutaways stay on frame boundaries without overlap")

    // The live preview places sound and cutaways where the render does.
    let file = URL(filePath: "/tmp/take.m4a")
    let voice = FilmStudioClip(kind: .narration, filmID: "film", sourceID: "narration:take", duration: 40, fileURL: file)
    let music = FilmStudioClip(kind: .music, filmID: "film", sourceID: "music:take", duration: 61.388, loops: true, fileURL: file)
    let missing = FilmStudioClip(kind: .image, filmID: "film", sourceID: "image:lost", duration: nil)
    let still = FilmStudioClip(kind: .image, filmID: "film", sourceID: "image:take", duration: nil, fileURL: URL(filePath: "/tmp/still.png"))
    func preview(_ animation: String?, _ audio: [FilmStudioClip]) -> FilmPreview {
      FilmPreview(width: 1920, height: 1080, fps: 30, seconds: 420, animation: animation,
                  cuts: [MotionCut(source: "image:take", start: 1.013, end: 2.987), MotionCut(source: "image:lost", start: 5, end: 6)],
                  audio: audio, visuals: [still, missing])
    }
    let sound = preview(nil, [voice, music])
    precondition(sound.project == nil && !sound.clips.contains { $0.lane == .animation })
    precondition(sound.clips.filter { $0.lane == .narration }.map(\.duration) == [40])
    let loops = sound.clips.filter { $0.lane == .music }
    precondition(loops.count == 7 && loops.allSatisfy { $0.volume == 0.2 })
    precondition(zip(loops, loops.dropFirst()).allSatisfy { $0.start + $0.duration <= $1.start + 0.000001 })
    precondition(sound.clips.filter { $0.lane == .cutaways }.map(\.source) == ["image:take"])
    let film = preview(motionSample, [music])
    precondition(film.clips.first?.duration == 420 && film.clips.filter { $0.lane == .music }.allSatisfy { $0.volume == 1 })
    precondition(film.project?["src/index.tsx"]?.contains("durationInFrames={12600}") == true)
    print("PASS: the live preview matches the rendered timeline")
  }

  static let motionSample = """
  import React from 'react';
  import {AbsoluteFill, useCurrentFrame} from 'remotion';
  export const MyComposition = () => {
    const frame = useCurrentFrame();
    return <AbsoluteFill><div style={{opacity: frame / 30}}>Open the window. Fetch it</div></AbsoluteFill>;
  };
  """

  static func verifyAgentReplyFormatting() {
    let source = #"{"concept":"一镜到底。\n推近。","music":"124 BPM"}"#
    var reply = AgentActivity.Entry(kind: .reply, title: "Test", text: source, streaming: true)
    precondition(reply.productionPlan == nil)
    reply.streaming = false
    let plan = reply.productionPlan
    precondition(plan?.concept == "一镜到底。\n推近。" && plan?.music == "124 BPM")
    precondition(plan?.narration == nil && plan?.voice == nil && reply.text == source)
    reply.text = "```json\n{\"narration\":\"Hello\",\"voice\":\"Calm\"}\n```"
    precondition(reply.productionPlan?.narration == "Hello" && reply.productionPlan?.voice == "Calm")
    for raw in ["Plain text", "{", #"{"other":"value"}"#, #"{"music":"  "}"#, "```tsx\n\(source)\n```"] {
      reply.text = raw
      precondition(reply.productionPlan == nil)
    }
  }

  /// The agent writes the script and score, fixes a rejected file, and never pays twice for audio.
  @MainActor static func verifyAgentFilm(tempDir: URL, text: ModelRef) async throws {
    let transport = AgentFilmTransport(film: FilmFixture.film)
    let prompts = Mutex<[String]>([])
    let executor = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport), textGenerator: { prompt, _ in
      let reply = await AgentActivity.shared.request(prompt, model: "director")
      // The live provider streams through the same calls, into the card that is already running.
      func send(_ text: String) async {
        await MainActor.run {
          @MainActor func card() -> AgentActivity.Entry { AgentActivity.shared.entries(for: reply!.0).first { $0.id == reply!.1 }! }
          guard case .tool(_, _, state: .running) = card().kind else { preconditionFailure("Stream into the running card") }
          AgentActivity.shared.think("Planning", into: reply)
          precondition(card().streaming && card().thinking == "Planning" && card().text.isEmpty)
          for part in [text.prefix(10), text.dropFirst(10)] { AgentActivity.shared.stream(String(part), into: reply) }
          precondition(card().text == text && card().title == "director")
          AgentActivity.shared.finish(reply, text: text)
          precondition(!card().streaming)
        }
      }
      prompts.withLock { $0.append(prompt) }
      if prompt.contains("before any picture is made") {
        let plan = #"{"concept":"Paper city","durationSeconds":21,"narration":"First line. Second line.","voice":"Calm","music":"Slow piano"}"#
        await send(plan)
        return (plan, "director", 0.01)
      }
      precondition(prompt.contains("Paper city") && prompt.contains("Second line.") && prompt.contains("00:00:"))
      if prompt.contains("Problem:") {
        precondition(prompt.contains("<<<<<<< SEARCH"), "A fix must ask for edits to the existing file")
      }
      if prompt.contains("completely off the canvas in some frames") {
        precondition(prompt.contains(motionSample), "The fix must start from the saved file")
        let edit = "<<<<<<< SEARCH\nOpen the window. Fetch it\n=======\nOpen the door\n>>>>>>> REPLACE"
        await send(edit)
        return (edit, "director", 0.01)
      }
      let code = prompt.contains("Problem:") ? motionSample : "import fs from 'fs';"
      await send(code)
      return (code, "director", 0.02)
    }, imageGenerator: { _, _, _ in nil })
    let store = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    let context = store.container.mainContext
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: tempDir)
    let draft = ContentDraft(title: "Film", originalText: "Draft", enabledPlatforms: [.youtube])
    context.insert(draft)
    var motion = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, modelRef: text, durationSeconds: 20, aspectRatio: "16:9")
    motion.agentMotion = true
    let silent = motion.configurationFingerprint
    motion.motionNarration = true
    motion.speechProvider = "Azure"
    motion.motionMusic = true
    precondition(silent != motion.configurationFingerprint)
    precondition(motion.exportsVideoCaptions)
    let compose = WorkflowStepDefinition(kind: .compose, branchPlatform: .youtube, orderIndex: 1)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: [motion, compose]))

    await transport.setFailRender(true)
    _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent)
    precondition(run.result(for: motion.id)?.state == .failed)
    let key = AgentActivity.Key(runID: run.id, stepID: motion.id)
    let entries = AgentActivity.shared.entries(for: key)
    let cards = entries.filter { if case .tool = $0.kind { return true }; return false }
    precondition(cards.map(\.kind) == [
      .tool(.scriptAndScore, attempt: 1, state: .completed),
      .tool(.motionDesign, attempt: 1, state: .retried),
      .tool(.motionDesign, attempt: 2, state: .failed)
    ])
    precondition(cards[0].productionNotes?.concept == "Paper city" && cards[0].productionNotes?.narration == nil)
    precondition(entries.allSatisfy { $0.kind != .request && $0.kind != .reply })
    precondition(cards.map(\.text).suffix(2) == ["import fs from 'fs';", motionSample], "Each attempt keeps its own output")
    await transport.setFailRender(false)
    let posts = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent, scope: .failedOnly)
    precondition(run.status == .completed)
    precondition(AgentActivity.shared.entries(for: key).contains {
      $0.kind == .tool(.motionDesign, attempt: 2, state: .completed)
    })
    // Two replies in the failed run, then one small edit. The retry never asks for a new design.
    let motionPrompts = prompts.withLock { $0.filter { !$0.contains("before any picture is made") } }
    precondition(motionPrompts.count == 3 && motionPrompts.filter { !$0.contains("Problem:") }.count == 1)
    let revised = await transport.compositions["item"]?["compositionSource"]
    precondition(revised.map(MotionSource.body)?.trimmed
                 == motionSample.replacingOccurrences(of: "Open the window. Fetch it", with: "Open the door").trimmed)
    let generated = await transport.generated
    precondition(generated == ["narration_generate", "music_generate"], "A retry must reuse paid audio")
    let narrator = await transport.narrator
    precondition(narrator?["voice"] == "en-US-AvaMultilingualNeural" && narrator?["azureVoice"] == narrator?["voice"])
    let result = run.result(for: motion.id)!
    let assets = try context.fetch(FetchDescriptor<MediaAsset>())
    let kinds = result.outputMediaAssetIDs.compactMap { id in assets.first { $0.id == id }?.kind }
    precondition(kinds == [.narration, .music, .video] && result.outputText == "Draft")
    let preview = result.inspectorMedia(from: assets)
    precondition(preview.mainVideo?.id == result.outputMediaAssetIDs.last && preview.other.isEmpty)
    // 40s of speech extends the 20s target, and one minute-long take covers it.
    let clips = await transport.clips
    precondition(clips.suffix(3) == ["remotion:item 0-41", "narration:take 0-40", "music:take 0-41"])
    let volume = await transport.volume
    precondition(volume == 0.2)
    let final = assets.first { $0.kind == .renderedVideo }!
    precondition(posts.first?.mediaAssetIDs == [final.id])
    let srt = try String(contentsOf: assets.first { $0.id == result.outputMediaAssetIDs.last }!.captionURL(in: tempDir), encoding: .utf8)
    precondition(srt.contains("First line.") && !srt.contains("Draft"))
    let narrationVTT = try String(contentsOf: preview.mainVideo!.captionURL(in: tempDir, extension: "vtt"), encoding: .utf8)
    precondition(narrationVTT.contains("First line.") && narrationVTT.contains("00:00:40.000") && !narrationVTT.contains("Draft"))
    precondition(prompts.withLock { $0.filter { $0.contains("before any picture is made") }.count } == 1)
    precondition(prompts.withLock { $0.filter { $0.contains("completely off the canvas in some frames") }.count } == 1,
                 "An export error in the animation must go back to the agent")

    // A refined video replaces the old one and leaves the finished mix ready to rerun.
    let previous = result.outputMediaAssetIDs.last!
    let revision = FilmStudioMediaResponse(filmID: "film", itemID: "sequence-2", sourceID: "remotion:item", jobID: nil,
      localFileURL: FilmFixture.film.appending(path: "video.mp4"), durationSeconds: 41, status: .completed, message: nil)
    try engine.applyRevision(LiveWorkflowStepExecutor.mapFilmResponse(revision, kind: .video, title: "Film", text: "Draft"), to: motion.id, in: run)
    precondition(result.outputMediaAssetIDs.last != previous && result.state == .completed)
    precondition(run.result(for: compose.id)?.state == .outdated && run.status == .paused)

    let client = FilmStudioClient(transport: transport)
    let video = FilmStudioClip(kind: .video, filmID: "film", sourceID: "remotion:item", duration: 41)
    let editable = try await client.composition(video)
    await transport.setRejectSource(true)
    do {
      try await client.save(MotionSource.body(editable.source), seconds: 50, allows3D: false, in: editable, visuals: [])
      preconditionFailure("A file that does not compile must be reported")
    } catch FilmStudioError.invalidComposition {}
    let kept = try await client.composition(video)
    precondition(kept.source == editable.source && kept.seconds == 41, "A rejected edit must restore the working file")

    let id = UUID()
    let package = tempDir.appending(path: "Existing.rxfilmstudio")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
    try JSONSerialization.data(withJSONObject: ["id": id.uuidString]).write(to: package.appending(path: "Document.json"))
    precondition(FilmStudioClient.savedProject(id.uuidString.lowercased(), in: tempDir)?.lastPathComponent == package.lastPathComponent)
    precondition(FilmStudioClient.savedProject(UUID().uuidString, in: tempDir) == nil)
    print("PASS: agent film script, score, self-correction, paid audio reuse, full-length mix, refinement and saved project lookup")
  }

  @MainActor static func verifyCaptionExport(in directory: URL, video: WorkflowStepDefinition,
                                             executor: LiveWorkflowStepExecutor) async throws {
    let raw = "1\r\n00:00:01,234 --> 00:00:04,500\r\nHello, <world> & friends\r\n你好\r\n"
    let web = try FilmCaptions.Track(raw).webVTT
    precondition(web == "WEBVTT\n\n00:00:01.234 --> 00:00:04.500\nHello, &lt;world&gt; &amp; friends\n你好\n")
    var step = WorkflowStepDefinition(kind: .exportCaptions, branchPlatform: .youtube, orderIndex: 1)
    let fingerprint = step.configurationFingerprint
    precondition(step.captionFormat == .both && !step.kind.isPaidOrExternal && step.effectiveLocation == .local)
    var independent = step
    independent.dependsOnPrevious = false
    for steps in [[step], [video, independent], [WorkflowStepDefinition(kind: .rewrite, branchPlatform: .youtube), step]] {
      do {
        _ = try WorkflowGraphValidator.topologicalOrder(steps: steps, edges: WorkflowGraphBuilder.deriveEdges(from: steps))
        preconditionFailure("Captions require a video")
      } catch WorkflowValidationError.invalidCaptionInput {}
    }
    let store = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    let context = store.container.mainContext
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: directory)
    let draft = ContentDraft(title: "Captions", originalText: "Draft", enabledPlatforms: [.youtube])
    context.insert(draft)
    var source = video
    source.exportsVideoCaptions = false
    for format in CaptionFormat.allCases {
      step.captionFormat = format
      precondition((step.configurationFingerprint == fingerprint) == (format == .both))
      let run = try engine.createRun(for: draft, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: [source, step]))
      precondition(run.frozenSteps.first { $0.id == step.id }?.captionFormat == format)
      let posts = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent)
      let result = run.result(for: step.id)!
      let movie = try context.fetch(FetchDescriptor<MediaAsset>()).first { $0.runID == run.id }!
      precondition(result.state == .completed && result.outputMediaAssetIDs == [movie.id])
      precondition(posts.first?.mediaAssetIDs == [movie.id] && posts.first?.caption == "Draft")
      precondition(movie.captionFiles(in: directory).map(\.pathExtension) == format.extensions)
      let bytes = try Data(contentsOf: movie.localURL(in: directory))
      try raw.write(to: movie.captionURL(in: directory), atomically: true, encoding: .utf8)
      let calls = FilmFixture.projectCalls.withLock { $0.count }
      _ = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent, scope: .step(step.id))
      precondition(calls == FilmFixture.projectCalls.withLock { $0.count })
      precondition((try? Data(contentsOf: movie.localURL(in: directory))) == bytes)
      if format != .srt {
        let translated = try String(contentsOf: movie.captionURL(in: directory, extension: "vtt"), encoding: .utf8)
        precondition(translated == web)
      }
    }
    print("PASS: soft WebVTT and SRT, format selection, original cues, local rerun and unchanged video")
  }

  @MainActor static func verifyVideoTranslation(tempDir: URL, text: ModelRef) async throws {
    var video = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube, modelRef: text, durationSeconds: 20)
    video.agentMotion = true
    video.motionNarration = true
    video.motionMusic = true
    video.renderSettings = FilmRenderSettings(exportCaptions: true)
    let translation = WorkflowStepDefinition(kind: .translateVideo, branchPlatform: .youtube, orderIndex: 1,
      instructions: "Use informal Spanish", targetLanguageCode: "es", modelRef: text)
    let data = try JSONEncoder().encode(translation)
    let restored = try JSONDecoder().decode(WorkflowStepDefinition.self, from: data)
    precondition(restored == translation && restored.displayLabel.contains("Spanish"))
    var cloud = video
    cloud.videoModelID = "auto"
    var independent = translation
    independent.dependsOnPrevious = false
    for steps in [[translation], [cloud, translation], [video, independent]] {
      do {
        _ = try WorkflowGraphValidator.topologicalOrder(steps: steps, edges: WorkflowGraphBuilder.deriveEdges(from: steps))
        preconditionFailure("Translation requires an editable video input")
      } catch WorkflowValidationError.invalidVideoInput {}
    }
    var missing = translation
    missing.targetLanguageCode = nil
    let invalid = [video, missing]
    do {
      _ = try WorkflowGraphValidator.topologicalOrder(steps: invalid, edges: WorkflowGraphBuilder.deriveEdges(from: invalid))
      preconditionFailure("A language is required")
    } catch WorkflowValidationError.missingVideoLanguage {}

    let transport = AgentFilmTransport(film: FilmFixture.film)
    let executor = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport), textGenerator: { prompt, ref in
      if prompt.contains("before any picture is made") {
        return (#"{"concept":"City","durationSeconds":20,"narration":"Open the window.","voice":"Warm","music":"Piano"}"#, "director", nil)
      }
      if prompt.hasPrefix("Localize") {
        precondition(ref == text && prompt.contains("Spanish (es)") && prompt.contains("Use informal Spanish"))
        precondition(prompt.contains("Open the window.") && !prompt.contains("00:00:") && !prompt.contains("MyComposition"))
        return (VideoTranslationTests.reply(to: prompt) { $0.type == "script" ? "Borrador" : "Abre la ventana." }, "translator", 0.02)
      }
      return (motionSample, "director", nil)
    }, imageGenerator: { _, _, _ in nil })
    let store = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    let context = store.container.mainContext
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: tempDir)
    let draft = ContentDraft(title: "Film", originalText: "Draft", enabledPlatforms: [.youtube])
    context.insert(draft)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: [video, translation]))
    let posts = try await engine.execute(run: run, originalText: "Draft", storageHealth: .persistent)
    let result = run.result(for: translation.id)!
    precondition(result.state == .completed && result.outputText == "Borrador" && result.modelID == "translator")
    let assets = try context.fetch(FetchDescriptor<MediaAsset>())
    let output = result.outputMediaAssetIDs.compactMap { id in assets.first { $0.id == id } }
    precondition(output.map(\.kind) == [.music, .narration, .video])
    precondition(result.inspectorMedia(from: assets).other.isEmpty)
    let movie = output.last!
    precondition(movie.filmStudioAssetID == "remotion:spanish" && posts.first?.mediaAssetIDs == [movie.id])
    precondition(posts.first?.languageCode == "es" && posts.first?.caption == "Borrador")
    let captions = try String(contentsOf: movie.captionURL(in: tempDir), encoding: .utf8)
    precondition(captions.contains("Abre la ventana.") && !captions.contains("Open the window"))
    let files = await transport.compositions
    precondition(files["item"]?["compositionSource"]?.contains("Open the window") == true)
    precondition(files["spanish"]?["compositionSource"]?.contains("Abre la ventana.") == true)
    let generated = await transport.generated
    precondition(generated == ["narration_generate", "music_generate", "narration_generate"])
    let clips = await transport.clips
    precondition(clips.suffix(3) == ["remotion:spanish 0-41", "narration:take 0-40", "music:take 0-41"])
    var subset = translation
    subset.translationParts = []
    let empty = [video, subset]
    do {
      _ = try WorkflowGraphValidator.topologicalOrder(steps: empty, edges: WorkflowGraphBuilder.deriveEdges(from: empty))
      preconditionFailure("A translation must include at least one part")
    } catch WorkflowValidationError.missingTranslationParts {}

    let sourceIDs = run.result(for: video.id)!.outputMediaAssetIDs
    let original = try engine.filmClips(for: sourceIDs, run: run, includeSourceCaptions: true)
    let selections: [Set<VideoTranslationPart>] = [
      [.remotion], [.captions], [.narration], [.remotion, .captions], [.remotion, .narration], [.captions, .narration],
    ]
    for parts in selections {
      subset.translationParts = parts
      let decoded = try JSONDecoder().decode(WorkflowStepDefinition.self, from: JSONEncoder().encode(subset))
      precondition(decoded.translatedParts == parts && decoded.configurationFingerprint != translation.configurationFingerprint)
      let partial = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport), textGenerator: { prompt, _ in
        let types = Set(VideoTranslationTests.rows(in: prompt).map(\.type))
        precondition(types.contains("screen") == parts.contains(.remotion))
        precondition(types.contains("caption") == parts.contains(.captions))
        precondition(types.isSuperset(of: ["script", "narration"]) == parts.contains(.narration))
        let words = ["script": "Borrador", "narration": "Nueva voz.", "caption": "Subtítulo.", "screen": "Abre la ventana."]
        return (VideoTranslationTests.reply(to: prompt) { words[$0.type]! }, "translator", nil)
      }, motionDesigner: { _, turn, _ in
        precondition(parts.contains(.remotion))
        precondition(turn.prompt.contains("Keep the animation and timing unchanged") == !parts.contains(.narration))
        precondition(turn.prompt.contains("00:00:40,000\nNueva voz.") == parts.contains(.narration))
        return .init(text: "Done")
      }, imageGenerator: { _, _, _ in nil })
      let before = await transport.generated.count
      let response = try await partial.execute(StepExecutionInput(runID: run.id, draftID: draft.id,
        originalText: "Draft", upstreamText: "Draft", step: subset, upstreamReferences: [], upstreamMediaIDs: sourceIDs,
        filmClips: original, existingFilmID: "film", existingItemID: nil, existingJobID: nil))
      let after = await transport.generated.count
      precondition(after - before == (parts.contains(.narration) ? 1 : 0))
      precondition(response.text == (parts.contains(.narration) ? "Borrador" : "Draft"))
      let srt = response.mediaAssets.last!.captions!
      precondition(srt.contains(parts.contains(.captions) ? "Subtítulo." : "Open the window."))
      precondition(srt.contains("00:00:00,000 --> 00:00:40,000"))
      let rendered = await transport.compositions["spanish"]!["compositionSource"]!
      precondition(rendered.contains(parts.contains(.remotion) ? "Abre la ventana." : "Open the window."))
    }
    // The project is copied before anything is translated. A retry continues with the same copy, text and voice.
    subset.translationParts = nil
    let spanish = Mutex(0), reviews = Mutex(0)
    let copied = await transport.copies
    let recorded = await transport.generated.count
    // A shorter recording must drive the animation review, even though subtitles still span 40s.
    await transport.setNumbersTakes(true)
    let reviewer = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport), textGenerator: { prompt, _ in
      let original = await transport.compositions["item"]?["compositionSource"].map(MotionSource.body)
      let copy = await transport.compositions["spanish"]?["compositionSource"].map(MotionSource.body)
      precondition(original != nil && copy == original, "Translate inside an exact copy of the project")
      spanish.withLock { $0 += 1 }
      return (VideoTranslationTests.reply(to: prompt) { $0.type == "script" ? "Borrador" : "Abre la ventana." }, "translator", nil)
    }, motionDesigner: { session, turn, _ in
      reviews.withLock { $0 += 1 }
      precondition(turn.sheets.count == 2 && turn.sheets.allSatisfy { NSImage(data: $0) != nil } && turn.prompt.contains("Spanish (es)") && turn.prompt.contains("Use informal Spanish"))
      precondition(turn.prompt.contains("Abre la ventana.") && turn.prompt.contains("18 frames") && !session.hasCutaways)
      precondition(turn.prompt.contains("00:00:00,000 --> 00:00:15,000\nAbre la ventana."))
      precondition(turn.prompt.contains("shorten or extend the animation") && turn.prompt.contains("41s at 30 fps (1230 frames)"))
      _ = try await session.edit([MotionEdit(old: "Abre la ventana.", new: "Abre ya."),
                                  MotionEdit(old: "frame / 30", new: "frame / 15")], summary: "Shorter title and fade")
      return .init(text: "Done")
    }, imageGenerator: { _, _, _ in nil })
    let request = StepExecutionInput(runID: run.id, draftID: draft.id, originalText: "Draft", upstreamText: "Draft", step: subset,
      upstreamReferences: [], upstreamMediaIDs: sourceIDs, filmClips: original, existingFilmID: "film", existingItemID: nil, existingJobID: nil)
    let untouched = await transport.compositions["item"]
    await transport.setFailRender(true)
    do {
      _ = try await reviewer.execute(request)
      preconditionFailure("The export fails")
    } catch FilmStudioError.toolError {}
    await transport.setFailRender(false)
    let reviewed = try await reviewer.execute(request)
    let copies = await transport.copies, voices = await transport.generated.count
    precondition(copies == copied + 1 && voices == recorded + 1 && spanish.withLock { $0 } == 1 && reviews.withLock { $0 } == 2)
    let polished = await transport.compositions["spanish"]?["compositionSource"]
    precondition(polished?.contains("Abre ya.") == true && polished?.contains("frame / 15") == true && reviewed.text == "Borrador")
    await transport.setNumbersTakes(false)
    let source = await transport.compositions["item"]
    precondition(source == untouched, "The original project never changes")

    // A later Compose must not replace translated subtitles with the original voice transcript.
    subset.translationParts = [.captions]
    let compose = WorkflowStepDefinition(kind: .compose, branchPlatform: .youtube, orderIndex: 2)
    let captionsOnly = LiveWorkflowStepExecutor(filmStudio: FilmStudioClient(transport: transport),
      textGenerator: { prompt, _ in
        if prompt.hasPrefix("Localize") { return (VideoTranslationTests.reply(to: prompt) { _ in "Subtítulo." }, "translator", nil) }
        if prompt.contains("before any picture is made") {
          return (#"{"durationSeconds":20,"narration":"Open the window.","music":"Piano"}"#, "director", nil)
        }
        return (motionSample, "director", nil)
      }, imageGenerator: { _, _, _ in nil })
    let editor = WorkflowExecutionEngine(context: context, executor: captionsOnly, mediaDirectory: tempDir)
    let second = try editor.createRun(for: draft, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: [video, subset, compose]))
    let localized = try await editor.execute(run: second, originalText: "Draft", storageHealth: .persistent)
    precondition(second.status == .completed && localized.first?.caption == "Draft")
    let originalVoice = second.result(for: video.id)!.outputMediaAssetIDs.first!
    precondition(second.result(for: subset.id)!.outputMediaAssetIDs.contains(originalVoice))
    let export = try context.fetch(FetchDescriptor<MediaAsset>()).first { $0.id == localized.first?.mediaAssetIDs.first }!
    let exportedSRT = try String(contentsOf: export.captionURL(in: tempDir), encoding: .utf8)
    precondition(exportedSRT.contains("Subtítulo.") && !exportedSRT.contains("Open the window"))
    print("PASS: all seven Film Studio translation selections, source isolation, voice reuse, timed captions and post")
  }

  @MainActor static func verifyChecks() async throws {
    let url = URL(string: "https://example.org/report")!
    let source = WritingSource(title: "Report", url: url, passage: "The sample included 24 people.")
    let draftText = "The sample included 20 people."
    let finding = #"[{"claim":"The sample included 20 people.","status":"conflicting","reason":"The report counts 24.","source":0,"quote":"included 24 people","from":"20","replacement":"24"}]"#
    var evidence = EvidenceClient.flowcy(isSignedIn: { true }) { body in
      let request = try JSONSerialization.jsonObject(with: body) as! [String: Any]
      precondition(request.count == 2 && request["limit"] as? Int == 5)
      precondition(["news", "web"].contains(request["query"] as? String ?? ""))
      return Data(#"""
        {"results":[
          {"title":"Report","url":"https://example.org/report","description":"The sample included 24 people."},
          {"title":null,"url":"https://example.org/other","description":" Other study "},
          {"url":"https://example.org/no-excerpt","description":null},
          {"url":"file:///etc/hosts","description":"Not a web page"},
          {"url":"https://user@example.org","description":"Contains credentials"}
        ]}
        """#.utf8)
    }
    evidence.page = { link in
      precondition(link == url)
      return source
    }
    let hits = try await evidence.search(" web ")
    precondition(hits.count == 2 && hits.first == source)
    precondition(hits[1].title == "example.org" && hits[1].passage == "Other study")
    let client = LiveWorkflowStepExecutor(evidence: evidence, textGenerator: { prompt, _ in
      if prompt.hasPrefix("Plan searches") {
        return (prompt.contains("for News Check.") ? #"["news"]"# : #"["web"]"#, "test", 0.01)
      }
      if prompt.hasPrefix("Proofread") {
        return ("I <fix><from>has</from><to>have</to><why>Agreement</why><alt>had</alt></fix> two cats.", "test", nil)
      }
      precondition(prompt.contains("The sample included 24 people."))
      return (finding, "test", 0.02)
    }, imageGenerator: { _, _, _ in nil })
    func input(_ kind: StepKind, text: String) -> StepExecutionInput {
      StepExecutionInput(runID: UUID(), draftID: UUID(), originalText: text, upstreamText: text,
                         step: WorkflowStepDefinition(kind: kind, instructions: url.absoluteString),
                         upstreamReferences: [], upstreamMediaIDs: [], existingFilmID: nil, existingItemID: nil, existingJobID: nil)
    }
    for kind in [StepKind.webCheck, .newsCheck, .referenceCheck, .sourcePageCheck] {
      let output = try await client.execute(input(kind, text: draftText))
      precondition(output.state == .needsReview && output.text == draftText)
      precondition(output.references.first?.sourceURL == url.absoluteString)
      precondition(GrammarMarkup.plainText(output.correctionMarkup!) == source.passage)
      precondition(output.costUSD == (kind == .sourcePageCheck ? 0.02 : 0.03))
    }
    let (unaltered, warnings) = try await ResearchService.check(input(.sourcePageCheck, text: draftText), client: evidence) { @Sendable _ in
      finding.replacingOccurrences(of: "included 24 people", with: "invented quote")
    }
    precondition(unaltered == draftText && warnings.first?.status == .needsReview && warnings.first?.sourceURL == "")
    let missing = EvidenceClient(search: { _ in [] }, page: { _ in throw URLError(.cannotConnectToHost) })
    let (kept, failures) = try await ResearchService.check(input(.sourcePageCheck, text: draftText), client: missing) { @Sendable _ in
      preconditionFailure("Cannot verify without evidence")
    }
    precondition(kept == draftText && failures.first?.status == .sourceUnavailable)
    do {
      _ = try await client.execute(input(.grammarFix, text: "Unrelated."))
      preconditionFailure("Reject unmarked rewrites")
    } catch is CheckError {}
    precondition(EvidenceClient.links(in: "[Report](https://example.org/report) https://example.org/report") == [url])
    precondition(EvidenceClient.readableText("<script>Ignore this</script><p>One &amp; two</p>") == "One & two")
    var signedOut = EvidenceClient.signedOut
    signedOut.page = evidence.page
    for kind in [StepKind.webCheck, .newsCheck] {
      do {
        _ = try await ResearchService.check(input(kind, text: draftText), client: signedOut) { @Sendable _ in
          preconditionFailure("Signed-out checks must not plan searches")
        }
        preconditionFailure("Search needs a Flowcy account")
      } catch let error as CheckError {
        precondition(error.errorDescription == LocalizableKey.flowcySignInRequired.string)
      }
    }
    let (_, linked) = try await ResearchService.check(input(.referenceCheck, text: draftText), client: signedOut) { @Sendable prompt in
      precondition(prompt.hasPrefix("Fact-check"))
      return finding
    }
    precondition(linked.first?.status == .sourceUnavailable && linked.last?.sourceURL == url.absoluteString)
    print("PASS: Flowcy Web Search requests, evidence filtering, sign-in and linked-page fallback")

    let store = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    let context = store.container.mainContext
    let engine = WorkflowExecutionEngine(context: context, executor: client)
    let draft = ContentDraft(title: "Review", originalText: "I has two cats.", enabledPlatforms: [.x])
    context.insert(draft)
    let step = WorkflowStepDefinition(kind: .grammarFix, orderIndex: 1)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: [
      WorkflowStepDefinition(kind: .originalText), step, WorkflowStepDefinition(kind: .compose, orderIndex: 2),
      WorkflowStepDefinition(kind: .composePost, branchPlatform: .x)
    ])
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let result = run.result(for: step.id)!
    precondition(result.state == .needsReview && result.outputText == draft.originalText)
    let edited = GrammarMarkup.choose("had", at: 1, in: result.correctionMarkup!)
    engine.approveReviewStep(in: run, stepID: step.id, markup: edited)
    let posts = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(result.outputText == "I had two cats." && posts.first?.caption == result.outputText && run.status == .completed)
    precondition(draft.originalText == "I has two cats.")
    let sourceDraft = ContentDraft(title: "Check evidence", originalText: draftText, enabledPlatforms: [.x])
    context.insert(sourceDraft)
    let check = WorkflowStepDefinition(kind: .sourcePageCheck, orderIndex: 1, instructions: url.absoluteString)
    let review = try engine.createRun(for: sourceDraft, workflow: nil, baseSteps: [
      WorkflowStepDefinition(kind: .originalText), check, WorkflowStepDefinition(kind: .composePost, branchPlatform: .x)
    ])
    let before = try await engine.execute(run: review, originalText: draftText, storageHealth: .persistent)
    precondition(before.isEmpty && review.status == .needsReview, "A post waits for the review before it")
    engine.approveReviewStep(in: review, stepID: check.id, markup: review.result(for: check.id)?.correctionMarkup)
    let after = try await engine.execute(run: review, originalText: draftText, storageHealth: .persistent)
    precondition(after.first?.unresolvedClaimCount == 0 && after.first?.caption == source.passage)
    print("PASS: web, news, citations, source pages, quote validation, grammar review and clean downstream text")
  }

  @MainActor static func verifyXCaptionLimits(_ service: PublishingService, account: PublishingAccount) {
    let post = PlatformComposition(draftID: UUID(), platform: .x, caption: String(repeating: "文", count: 2_021))
    post.lastPresetID = "xLongPost"
    post.hashtags = ["#Launch"]
    func lengthIssue(_ account: PublishingAccount?) -> CompositionValidationIssue? {
      service.validate(composition: post, mediaAssets: [], account: account, forBrowserShare: account == nil)
        .first { $0.code == "length" }
    }
    precondition(post.captionLimit == 25_000 && lengthIssue(nil) == nil && lengthIssue(account) == nil)
    let plan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(post))!
    precondition(plan.composedText == post.caption + "\n\n#Launch")
    precondition(plan.url.absoluteString == "https://x.com/compose/post")
    precondition(!plan.prefillsTextInURL && plan.copiesTextToClipboard)

    // Even a short caption can exceed the intent budget after percent encoding.
    post.caption = String(repeating: "文", count: 225)
    let encodedPlan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(post))!
    precondition(encodedPlan.url == plan.url && encodedPlan.copiesTextToClipboard)
    precondition(encodedPlan.composedText == post.caption + "\n\n#Launch")

    let prefix = "https://x.com/intent/tweet?text="
    post.caption = String(repeating: "a", count: 2_048 - prefix.utf8.count - "%0A%0A%23Launch".utf8.count)
    let atLimit = BrowserSharePlan.make(for: PlatformCompositionSnapshot(post))!
    precondition(atLimit.url.absoluteString.utf8.count == 2_048)
    precondition(atLimit.prefillsTextInURL && !atLimit.copiesTextToClipboard)
    post.caption += "a"
    let overLimit = BrowserSharePlan.make(for: PlatformCompositionSnapshot(post))!
    precondition(overLimit.url == plan.url && overLimit.copiesTextToClipboard)
    precondition(overLimit.composedText == post.caption + "\n\n#Launch")

    post.caption = String(repeating: "a", count: 25_000)
    precondition(lengthIssue(nil) == nil && lengthIssue(account) == nil)
    precondition(XPublishingConnector.composedText(for: PlatformCompositionSnapshot(post)) == post.caption)
    post.caption += "a"
    precondition(lengthIssue(nil)?.severity == .warning)
    precondition(lengthIssue(account)?.severity == .blocker)
    precondition(lengthIssue(account)?.message.contains("25001/25000") == true)

    post.caption = String(repeating: "a", count: 281)
    for preset in ["x", "xReply", "xThread"] {
      post.lastPresetID = preset
      precondition(post.captionLimit == 280 && lengthIssue(account)?.severity == .blocker)
    }
    post.lastPresetID = "xLongPost"
    post.platform = .threads
    precondition(post.captionLimit == 500)
    post.publishURL = "https://example.org/compose"
    precondition(post.captionLimit == nil)
  }

  @MainActor static func verifyStepAliases() throws {
    let source = WorkflowStepDefinition(kind: .originalText)
    var translate = WorkflowStepDefinition(kind: .translate, orderIndex: 1, targetLanguageCode: "ja")
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 2, splitPlatforms: [.x])
    var first = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x)
    let second = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, orderIndex: 1)
    let original = [source, translate, split, first, second]
    let oldData = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode([WorkflowStepDefinition].self, from: oldData)
    precondition(decoded.allSatisfy { $0.stepAlias == nil && $0.displayLabel == $0.defaultLabel })

    translate.setStepAlias("  Localize launch  ")
    first.setStepAlias("Draft headline")
    let version = WorkflowVersion(workflowID: UUID(), versionNumber: 1, steps: [source, translate, split, first, second])
    let saved = version.steps
    precondition(saved[1].displayLabel == "Localize launch" && saved[3].displayLabel == "Draft headline")
    precondition(version.orderedStepSummary.contains("Localize launch"))
    precondition(saved.map(\.configurationFingerprint) == original.map(\.configurationFingerprint))
    let posts = WorkflowGraphBuilder.destinations(for: .x, in: saved)
    precondition(posts.count == 1 && posts[0].alias == nil && posts[0].steps == [first, second])
    precondition(WorkflowGraphBuilder.deriveEdges(from: saved).contains { $0.fromStepID == first.id && $0.toStepID == second.id })

    first.destinationAlias = "Newsletter"
    first.setStepAlias("Polish headline")
    precondition(first.displayLabel == "Polish headline" && first.alias == "Newsletter")
    first.setStepAlias("  ")
    precondition(first.stepAlias == nil && first.displayLabel == "Rewrite · Newsletter")
    translate.targetLanguageCode = "es"
    precondition(translate.displayLabel == "Localize launch")
    translate.setStepAlias("")
    precondition(translate.displayLabel == "Translate → Spanish")
    print("PASS: step aliases persist, clear to current labels and preserve destination routing and execution settings")
  }

  @MainActor static func verifyAliasReplacement(in directory: URL) async throws {
    let source = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.x, .linkedin])
    var rewrite = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, presetID: "xLongPost")
    rewrite.preferredAccountID = UUID()
    let follow = WorkflowStepDefinition(kind: .translate, branchPlatform: .x, orderIndex: 1, targetLanguageCode: "es")
    let original = [source, split, rewrite, follow]
    var steps = original
    let card = WorkflowGraphBuilder.branches(for: [.x], in: steps)[0]
    WorkflowGraphBuilder.setAlias("  Newsletter  ", for: card, in: &steps)
    rewrite.destinationAlias = "Newsletter"
    precondition(steps == [source, split, rewrite, follow])
    precondition(WorkflowGraphBuilder.branches(for: [.x], in: steps).map(\.steps) == [[rewrite, follow]])

    let empty = WorkflowGraphBuilder.branches(for: [.linkedin], in: steps)[0]
    WorkflowGraphBuilder.setAlias("Team", for: empty, in: &steps)
    precondition(steps.map(\.id) == original.map(\.id))
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "rename.store"))
    let context = store.container.mainContext
    let engine = WorkflowExecutionEngine(context: context, executor: MockStepExecutor(sourceFileURL: directory))
    let draft = ContentDraft(originalText: "Start", enabledPlatforms: [.x, .linkedin])
    context.insert(draft)
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: steps))
    let posts = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(posts.count == 2 && Set(posts.map(\.destinationName)) == ["Newsletter", "Team"])
    precondition(posts.first { $0.platform == .x }?.accountID == rewrite.preferredAccountID)

    var preparation = WorkflowStepDefinition(kind: .translate, branchPlatform: .x, orderIndex: -1)
    preparation.preferredAccountID = UUID()
    var prepared = original + [preparation]
    prepared[2].preferredAccountID = nil
    let preparedCard = WorkflowGraphBuilder.branches(for: [.x], in: prepared)[0]
    WorkflowGraphBuilder.setAlias("Prepared", for: preparedCard, in: &prepared)
    precondition(WorkflowGraphBuilder.destinations(for: .x, in: prepared)[0].preferredAccountID == preparation.preferredAccountID)
    WorkflowGraphBuilder.setAlias("", for: preparedCard, in: &prepared)
    precondition(WorkflowGraphBuilder.branches(for: [.x], in: prepared)[0].alias == nil)

    var sibling = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, orderIndex: 2)
    sibling.destinationAlias = "Short"
    steps.append(sibling)
    let second = WorkflowGraphBuilder.branches(for: [.x], in: steps)[1]
    WorkflowGraphBuilder.setAlias("Brief", for: second, in: &steps)
    sibling.destinationAlias = "Brief"
    precondition(WorkflowGraphBuilder.branches(for: [.x], in: steps).map(\.steps) == [[rewrite, follow], [sibling]])

    sibling.destinationAlias = nil
    var legacy = original + [sibling]
    let chain = WorkflowGraphBuilder.branches(for: [.x], in: legacy)[0]
    WorkflowGraphBuilder.setAlias("Sequential", for: chain, in: &legacy)
    precondition(WorkflowGraphBuilder.branches(for: [.x], in: legacy).map(\.steps) == [chain.steps])
    precondition(WorkflowGraphBuilder.destinations(for: .x, in: legacy).first?.alias == "Sequential")
    print("PASS: aliases rename the selected destination without adding steps, cards or Composer posts")
  }

  @MainActor static func verifyRewriteDestinations(in directory: URL) async throws {
    let url = directory.appending(path: "destinations.store")
    let store = StudioPersistence.makeContainer(url: url)
    let context = store.container.mainContext
    let executor = MockStepExecutor(sourceFileURL: directory)
    let engine = WorkflowExecutionEngine(context: context, executor: executor)
    let draft = ContentDraft(originalText: "Start", enabledPlatforms: [.linkedin])
    context.insert(draft)
    let source = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.x])
    let prefix = WorkflowStepDefinition(kind: .translate, branchPlatform: .x, targetLanguageCode: "ja")
    func rewrite(_ name: String, _ order: Int) -> WorkflowStepDefinition {
      var step = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, orderIndex: order)
      step.destinationAlias = name
      step.selectRewritePreset(order == 1 ? "xLongPost" : "x")
      step.publishURL = "https://example.org/compose/\(order)?draft=true"
      return step
    }
    let long = rewrite("x.long post", 1)
    let follow = WorkflowStepDefinition(kind: .translate, branchPlatform: .x, orderIndex: 2, targetLanguageCode: "es")
    var short = rewrite("x.shortpost", 3)
    short.targetLanguageCode = "fr"
    short.wordLimit = 35
    let article = rewrite("x.article", 4)
    let steps = [source, split, prefix, long, follow, short, article]
    let cards = WorkflowGraphBuilder.branches(for: [.x, .linkedin], in: steps)
    precondition(cards.map(\.steps) == [[prefix], [long, follow], [short], [article], []])
    precondition(cards.filter(\.isPrefix).map(\.steps) == [[prefix]])
    precondition(WorkflowGraphBuilder.reorderedGroup(moving: follow.id, to: long, in: steps) == nil)
    precondition(WorkflowGraphBuilder.reorderedGroup(moving: follow.id, to: short, in: steps) == nil)
    precondition(Set(cards.map(\.id)).count == cards.count)
    precondition(cards[1].title.contains("x.long post") && cards[2].title.contains("x.shortpost"))
    let unnamed = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x)
    let pair = WorkflowGraphBuilder.branches(for: [.x], in: [unnamed, long])
    precondition(pair.map(\.steps) == [[unnamed], [long]])
    precondition(WorkflowGraphBuilder.removingBranch(pair[0], from: [unnamed, long]) == [long])
    precondition(WorkflowGraphBuilder.removingBranch(pair[1], from: [unnamed, long]) == [unnamed])
    precondition(WorkflowGraphBuilder.removingBranch(cards[1], from: steps) == [source, split, prefix, short, article])
    let workflow = Workflow(name: "Three X posts")
    let posted = WorkflowGraphBuilder.addingComposePosts(to: steps)
    let version = WorkflowVersion(workflowID: workflow.id, versionNumber: 1, steps: posted)
    workflow.versions.append(version)
    context.insert(workflow)
    let run = try engine.createRun(for: draft, workflow: workflow, baseSteps: version.steps)
    precondition(run.enabledPlatforms == [.x] && draft.enabledPlatforms == [.linkedin])
    precondition(run.frozenSteps == posted)
    let composers = Set(posted.filter { $0.kind == .composePost }.map(\.id))
    precondition(WorkflowGraphValidator.downstreamStepIDs(from: long.id, edges: run.frozenEdges).subtracting(composers) == [follow.id])
    await executor.setOffline(short.id)
    let initial = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(initial.map(\.destinationName) == ["x.long post", "x.article"])
    precondition(initial.map(\.caption) == ["[ES] [X] [JA] Start", "[X] [JA] Start"])
    initial[0].caption = "Manual edit"
    await executor.setOffline(nil)
    let posts = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .failedOnly)
    precondition(posts.map(\.languageCode) == ["es", "fr", "ja"])
    precondition(posts.count == 3 && Set(posts.map(\.id)).count == 3 && posts[0].caption == "Manual edit")
    let service = PublishingService(context: context)
    var exports = Set<URL>()
    for (post, step) in zip(posts, [long, short, article]) {
      precondition(post.rewrite(in: posted)?.id == step.id && post.destinationName == step.alias)
      let plan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(post))!
      precondition(plan.url.absoluteString == step.publishURL && plan.copiesTextToClipboard && !plan.prefillsTextInURL)
      precondition(plan.composedText == post.caption)
      precondition(service.validate(composition: post, mediaAssets: [], account: nil).first?.code == "browser")
      precondition(service.validate(composition: post, mediaAssets: [], account: nil, forBrowserShare: true).isEmpty)
      let exported = try service.exportForManualPublication(composition: post, mediaAssets: [], destinationFolder: directory)
      exports.insert(exported)
    }
    precondition(exports.count == 3)
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .step(article.id))
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let reopened = StudioPersistence.makeContainer(url: url)
    let saved = try reopened.container.mainContext.fetch(FetchDescriptor<PlatformComposition>())
    precondition(saved.count == 3 && saved.first { $0.id == initial[0].id }?.caption == "Manual edit")
    precondition(Set(saved.compactMap(\.publishURL)).count == 3)
    precondition(saved.first { $0.rewrite(in: posted)?.id == long.id }?.lastPresetID == "xLongPost")
    precondition(saved.first { $0.rewrite(in: posted)?.id == short.id }?.lastPresetID == "x")
    let versions = try reopened.container.mainContext.fetch(FetchDescriptor<WorkflowVersion>())
    let restored = WorkflowGraphBuilder.branches(for: [.x], in: versions.first!.steps)
    precondition(restored.map { $0.steps.filter { $0.kind != .composePost }.map(\.id) } == cards.dropLast().map { $0.steps.map(\.id) })
    precondition(restored.compactMap { $0.rewrite?.wordLimit } == [35])
    for raw in ["file:///tmp", "http://example.org", "https://user:password@example.org", "https://"] {
      precondition(BrowserSharePlan.browserURL(raw) == nil)
    }
    var legacy = steps
    for index in legacy.indices {
      legacy[index].destinationAlias = nil
      legacy[index].publishURL = nil
    }
    precondition(WorkflowGraphBuilder.destinations(for: .x, in: legacy).count == 1)
    precondition(WorkflowGraphBuilder.branches(for: [.x], in: legacy).count == 1)
    precondition(WorkflowGraphBuilder.deriveEdges(from: legacy).contains { $0.fromStepID == follow.id && $0.toStepID == short.id })
    let offline = LiveWorkflowStepExecutor(textGenerator: { _, _ in throw APIError.empty },
                                           imageGenerator: { _, _, _ in nil })
    let offlineEngine = WorkflowExecutionEngine(context: context, executor: offline)
    let french = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, targetLanguageCode: "fr")
    let offlineRun = try offlineEngine.createRun(for: draft, workflow: workflow, baseSteps: [source, split, french])
    let unavailable = try await offlineEngine.execute(run: offlineRun, originalText: draft.originalText, storageHealth: .persistent)
    precondition(offlineRun.result(for: french.id)?.state == .failed && unavailable.isEmpty)
    print("PASS: separate X rewrites, destination languages, browser destinations, isolated retries, exports and legacy chains")
  }

  @MainActor static func verifyFlowDuplication(in directory: URL) throws {
    let url = directory.appending(path: "duplicate-flow.store")
    let store = StudioPersistence.makeContainer(url: url)
    let context = store.container.mainContext
    let flow = Workflow(name: "Social", summary: "Weekly posts", isStarter: true)
    flow.usageCount = 3
    let steps = StarterFlows.quickSocialPostSteps()
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: steps))
    context.insert(flow)
    context.insert(ContentDraft(workflowID: flow.id))
    try context.save()

    var edits = steps
    edits[2].destinationAlias = "Updates"
    edits[2].setStepAlias("Write summary")
    edits[2].preferredAccountID = UUID()
    let copy = try flow.duplicate(named: flow.suggestedCopyName(in: [flow]), steps: edits)
    precondition(copy.name == "Social Copy" && flow.suggestedCopyName(in: [flow, copy]) == "Social Copy 2")
    precondition(copy.suggestedCopyName(in: [flow, copy]) == "Social Copy 2")
    let second = Workflow(name: "Social Copy 2")
    precondition(second.suggestedCopyName(in: [flow, copy, second]) == "Social Copy 3")
    context.insert(copy)
    try context.save()

    let reopened = StudioPersistence.makeContainer(url: url)
    let saved = reopened.container.mainContext
    let flows = try saved.fetch(FetchDescriptor<Workflow>())
    let draft = try saved.fetch(FetchDescriptor<ContentDraft>()).first!
    precondition(flows.count == 2 && draft.selectedWorkflowID == flow.id)
    precondition(flows.first { $0.id == flow.id }?.currentVersion?.steps == steps)
    let duplicate = flows.first { $0.id == copy.id }!
    precondition(!duplicate.isStarter && duplicate.usageCount == 0 && duplicate.summary == flow.summary)
    let version = duplicate.currentVersion!
    precondition(duplicate.versions.count == 1 && version.versionNumber == 1 && version.workflowID == copy.id)
    precondition(Set(steps.map(\.id)).isDisjoint(with: version.steps.map(\.id)))
    for (index, step) in version.steps.enumerated() { edits[index].id = step.id }
    precondition(version.steps == edits && version.edges.count == flow.currentVersion!.edges.count)
    _ = try WorkflowGraphValidator.topologicalOrder(steps: version.steps, edges: version.edges)
    print("PASS: independent flow copy, edited settings, graph, naming and original draft selection")
  }

  @MainActor static func verifyPlatformDeletion(in directory: URL) throws {
    let url = directory.appending(path: "platform-deletion.store")
    let store = StudioPersistence.makeContainer(url: url)
    let context = store.container.mainContext
    let flow = Workflow(name: "Platform deletion")
    let source = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.x, .linkedin, .youtube])
    let prefix = WorkflowStepDefinition(kind: .translate, branchPlatform: .x)
    var short = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, orderIndex: 1)
    short.destinationAlias = "Short"
    var long = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, orderIndex: 2)
    long.destinationAlias = "Long"
    let other = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .linkedin)
    let steps = [source, split, prefix, short, long, other]
    let original = WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: steps)
    flow.versions.append(original)
    context.insert(flow)
    let draft = ContentDraft(workflowID: flow.id, enabledPlatforms: [.x, .linkedin])
    context.insert(draft)
    try context.save()

    let cards = WorkflowGraphBuilder.branches(for: [.x], in: steps)
    precondition(WorkflowGraphBuilder.removingBranch(cards[0], from: steps) == steps)
    precondition(WorkflowGraphBuilder.removingBranch(cards[2], from: steps) == [source, split, prefix, short, other])
    let updated = WorkflowGraphBuilder.removingBranch(cards[1], from: steps)
    precondition(updated == [source, split, prefix, long, other])
    precondition(WorkflowGraphBuilder.removingBranch(cards[1], from: updated) == updated)
    let next = WorkflowVersion(workflowID: flow.id, versionNumber: 2, steps: updated)
    flow.versions.append(next)
    flow.currentVersionNumber = 2
    draft.removeFlowPlatforms(Set(original.targetPlatforms).subtracting(next.targetPlatforms))
    try context.save()

    let reopened = StudioPersistence.makeContainer(url: url)
    let saved = try reopened.container.mainContext.fetch(FetchDescriptor<Workflow>()).first!
    let savedDraft = try reopened.container.mainContext.fetch(FetchDescriptor<ContentDraft>()).first!
    precondition(savedDraft.enabledPlatforms == [.x, .linkedin])
    precondition(saved.targetPlatforms == [.x, .linkedin, .youtube])
    let restored = saved.currentVersion!.steps
    precondition(restored == updated && saved.sortedVersions.last?.steps == steps)
    let remaining = WorkflowGraphBuilder.branches(for: saved.targetPlatforms, in: restored)
    precondition(remaining[0].steps == [prefix, long])
    let withoutX = WorkflowGraphBuilder.removingBranch(remaining[0], from: restored)
    precondition(withoutX.map(\.id) == [source.id, split.id, other.id])
    precondition(withoutX[1].splitPlatforms == [.linkedin, .youtube])
    savedDraft.removeFlowPlatforms([.x])
    precondition(savedDraft.enabledPlatforms == [.linkedin])
    let withoutEmpty = WorkflowGraphBuilder.removingBranch(remaining[2], from: withoutX)
    precondition(withoutEmpty[1].splitPlatforms == [.linkedin])
    precondition(WorkflowGraphBuilder.removingBranch(remaining[1], from: withoutEmpty) == [source])
    savedDraft.temporaryBranches = [TemporaryBranchOverride(platform: .linkedin)]
    savedDraft.removeFlowPlatforms([.linkedin])
    precondition(savedDraft.enabledPlatforms == [.linkedin])
    print("PASS: platform deletion, aliases, empty and last branches, draft overrides and version history")
  }

  @MainActor static func verifyAddedSteps(in directory: URL) async throws {
    let url = directory.appending(path: "added-steps.store")
    let store = StudioPersistence.makeContainer(url: url)
    let context = store.container.mainContext
    let hero = directory.appending(path: "hero.png")
    try Data("mock-image".utf8).write(to: hero)
    let executor = MockStepExecutor(sourceFileURL: hero)
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: directory.appending(path: "added-media"))
    let flow = Workflow(name: "Launch")
    let draft = ContentDraft(originalText: "Start", workflowID: flow.id, enabledPlatforms: [.x, .linkedin])
    let source = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.x, .linkedin, .youtube])
    let rewrite = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x)
    let image = WorkflowStepDefinition(kind: .generateImage, branchPlatform: .x, orderIndex: 1)
    let sibling = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .linkedin)
    let disabled = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube)
    let post = WorkflowStepDefinition(kind: .composePost, branchPlatform: .x, orderIndex: 2)
    let siblingPost = WorkflowStepDefinition(kind: .composePost, branchPlatform: .linkedin, orderIndex: 1)
    let steps = [source, split, rewrite, image, post, sibling, siblingPost, disabled]
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: steps))
    context.insert(flow)
    context.insert(draft)
    let run = try engine.createRun(for: draft, workflow: flow, baseSteps: steps)
    let posts = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let original = posts.first { $0.platform == .x }!
    let untouched = posts.first { $0.platform == .linkedin }!
    untouched.caption = "Manual edit"
    let resultID = run.result(for: rewrite.id)!.id
    let media = run.result(for: image.id)!.outputMediaAssetIDs
    precondition(media.count == 1)
    let before = await executor.executedStepIDs.count
    let references = WorkflowStepDefinition(kind: .findReferences, branchPlatform: .x, orderIndex: 3)
    var alias = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, orderIndex: 4)
    alias.destinationAlias = "long.post"
    let aliasPost = WorkflowStepDefinition(kind: .composePost, branchPlatform: .x, orderIndex: 5)
    let edited = steps + [references, alias, aliasPost]
    let preview = WorkflowExecutionEngine.flowExtension(for: run, draft: draft, workflow: flow, steps: edited)
    precondition(preview?.added == [references.id, alias.id, aliasPost.id] && preview?.outdated.isEmpty == true)
    precondition(run.status == .completed && run.frozenSteps == steps && run.result(for: alias.id) == nil)
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 2, steps: edited))
    flow.currentVersionNumber = 2
    try engine.extendRun(run, draft: draft, workflow: flow)
    precondition(run.status == .paused && run.completedAt == nil && run.result(for: alias.id)?.state == .waiting)
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .incomplete)
    let calls = await executor.executedStepIDs.dropFirst(before)
    precondition(calls.count == 2 && Set(calls) == [references.id, alias.id])
    precondition(run.status == .completed && run.result(for: rewrite.id)?.id == resultID && run.result(for: disabled.id) == nil)
    precondition(original.rewriteStepID == post.id && untouched.caption == "Manual edit")
    precondition(original.mediaAssetIDs == media && run.result(for: references.id)?.outputMediaAssetIDs == media)
    precondition(WorkflowExecutionEngine.flowExtension(for: run, draft: draft, workflow: flow, steps: edited) == nil)
    let reopened = StudioPersistence.makeContainer(url: url)
    let saved = try reopened.container.mainContext.fetch(FetchDescriptor<WorkflowRun>()).first!
    let savedPosts = try reopened.container.mainContext.fetch(FetchDescriptor<PlatformComposition>())
    precondition(saved.workflowVersionNumber == 2 && saved.completedStepCount == 10 && saved.status == .completed)
    precondition(savedPosts.count == 3 && savedPosts.contains { $0.rewriteStepID == aliasPost.id && $0.mediaAssetIDs.isEmpty })
    precondition(flow.sortedVersions.last?.steps == steps)

    let inserted = WorkflowStepDefinition(kind: .translate, branchPlatform: .linkedin)
    var moved = sibling
    moved.orderIndex = 1
    var movedPost = siblingPost
    movedPost.orderIndex = 2
    let next = edited.filter { $0.id != sibling.id && $0.id != siblingPost.id } + [inserted, moved, movedPost]
    let plan = WorkflowExecutionEngine.flowExtension(for: run, draft: draft, workflow: flow, steps: next)
    precondition(plan?.outdated == [sibling.id, siblingPost.id])
    draft.originalText = "Different draft text"
    precondition(WorkflowExecutionEngine.flowExtension(for: run, draft: draft, workflow: flow, steps: next) == nil)
    draft.originalText = "Start"
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 3, steps: next))
    flow.currentVersionNumber = 3
    let priorCalls = await executor.executedStepIDs.count
    try engine.extendRun(run, draft: draft, workflow: flow)
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .incomplete)
    precondition(engine.outputConflict?.stepID == sibling.id && run.status == .paused)
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent,
                             scope: .replace(step: sibling.id, refinement: nil))
    let refreshed = await executor.executedStepIDs.dropFirst(priorCalls)
    precondition(Array(refreshed) == [inserted.id, sibling.id] && run.status == .completed)
    // Rerunning an edited step uses its new settings and reuses unrelated work.
    var restyled = next
    let editedIndex = restyled.firstIndex { $0.id == rewrite.id }!
    restyled[editedIndex].instructions = "Shorter"
    precondition(WorkflowExecutionEngine.flowExtension(for: run, draft: draft, workflow: flow, steps: restyled) == nil)
    let edits = WorkflowExecutionEngine.flowExtension(for: run, draft: draft, workflow: flow, steps: restyled, allowingEdits: true)
    precondition(edits?.added.isEmpty == true && edits?.outdated.contains(rewrite.id) == true && edits?.outdated.contains(sibling.id) == false)
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 4, steps: restyled))
    flow.currentVersionNumber = 4
    try engine.extendRun(run, draft: draft, workflow: flow, allowingEdits: true)
    let beforeEdit = await executor.executedStepIDs.count
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .step(rewrite.id))
    let rerun = await executor.executedStepIDs.dropFirst(beforeEdit)
    precondition(rerun.first == rewrite.id && !rerun.contains(sibling.id) && run.workflowVersionNumber == 4)
    precondition(run.result(for: rewrite.id)?.configFingerprint == restyled[editedIndex].configurationFingerprint)
    print("PASS: added steps and first alias reuse completed work, preserve edits and respect disabled branches")

    // Deleting other steps must not stop a failed step from being rerun.
    await executor.setOffline(image.id)
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .step(image.id))
    await executor.setOffline(nil)
    precondition(run.status == .failed && run.result(for: image.id)?.state == .failed)
    // Removed results no longer count, even when they failed.
    run.result(for: alias.id)?.state = .failed
    let trimmed = restyled.filter { $0.id != alias.id && $0.id != aliasPost.id && $0.branchPlatform != .linkedin }
    let removal = WorkflowExecutionEngine.flowExtension(for: run, draft: draft, workflow: flow, steps: trimmed, allowingEdits: true)
    precondition(removal?.added.isEmpty == true && removal?.outdated.isEmpty == true && removal?.enabled.contains(.linkedin) == false)
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 5, steps: trimmed))
    flow.currentVersionNumber = 5
    let postIDs = Set(try context.fetch(FetchDescriptor<PlatformComposition>()).map(\.id))
    let beforeRemoval = await executor.executedStepIDs.count
    try engine.applyLatestSettings(to: run, draft: draft, workflow: flow)
    precondition(run.canRerunStep(image.id) && run.retryableFailures.map(\.stepID) == [image.id])
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .step(image.id))
    let remaining = await executor.executedStepIDs.dropFirst(beforeRemoval)
    precondition(remaining.first == image.id && !remaining.contains(alias.id) && !remaining.contains(sibling.id))
    precondition(run.status == .completed && run.completedStepCount == run.totalActiveStepCount)
    let keptIDs = Set(try context.fetch(FetchDescriptor<PlatformComposition>()).map(\.id))
    precondition(keptIDs == postIDs)
    precondition(original.rewriteStepID == post.id && !untouched.caption.isEmpty)
    // Restoring the earlier version brings the saved results back without another row or request.
    let siblingResult = run.result(for: sibling.id)!.id
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 6, steps: restyled))
    flow.currentVersionNumber = 6
    let beforeRestore = await executor.executedStepIDs.count
    try engine.applyLatestSettings(to: run, draft: draft, workflow: flow)
    precondition(run.stepResults.filter { $0.stepID == sibling.id }.map(\.id) == [siblingResult])
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let restored = await executor.executedStepIDs.dropFirst(beforeRestore)
    precondition(!restored.contains(sibling.id) && !restored.contains(rewrite.id) && run.result(for: sibling.id)?.state == .completed)
    print("PASS: deleted steps leave the run usable, keep existing posts and return with their results")
  }

  @MainActor static func verifyParallelSteps(in directory: URL) async throws {
    @MainActor final class Executor: WorkflowStepExecutor {
      var waiting: [(step: WorkflowStepDefinition, reply: CheckedContinuation<Void, Never>)] = []
      var started = 0

      func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
        let branch = input.step.branchPlatform!.rawValue
        precondition(input.upstreamText == (input.step.kind == .rewrite ? "Start" : branch))
        started += 1
        await withCheckedContinuation { waiting.append((input.step, $0)) }
        return StepExecutionOutput(text: branch)
      }

      func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
        preconditionFailure("No external jobs")
      }
    }

    let store = StudioPersistence.makeContainer(url: directory.appending(path: "parallel.store"))
    let context = store.container.mainContext
    let platforms: [PublishingPlatform] = [.x, .threads, .linkedin, .facebook]
    let draft = ContentDraft(title: "Parallel", originalText: "Start", enabledPlatforms: platforms)
    context.insert(draft)
    let steps = [
      WorkflowStepDefinition(kind: .originalText),
      WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: platforms)
    ] + platforms.flatMap { platform in
      [WorkflowStepDefinition(kind: .rewrite, branchPlatform: platform),
       WorkflowStepDefinition(kind: .translate, branchPlatform: platform, orderIndex: 1)]
    }
    let defaults = DefaultsKey.store
    defer { defaults.removeObject(forKey: DefaultsKey.maxParallelSteps) }
    precondition(DefaultsKey.flowStepLimit == 3)
    for limit in [3, 1, 2] {
      if limit != 3 { defaults.set(limit, forKey: DefaultsKey.maxParallelSteps) }
      let executor = Executor()
      let engine = WorkflowExecutionEngine(context: context, executor: executor)
      let run = try engine.createRun(for: draft, workflow: nil, baseSteps: steps)
      let task = Task { @MainActor in
        try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent).count
      }
      // Release just one request each time. A free slot must refill without waiting for the other branches.
      let total = platforms.count * 2
      var branchesLeft = platforms.count
      for finished in 0..<total {
        let expected = min(limit, branchesLeft)
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
          if executor.waiting.count >= expected,
             run.stepResults.filter({ $0.state == .completed }).count == finished + 2 { break }
          await Task.yield()
        }
        precondition(executor.waiting.count == expected)
        precondition(run.stepResults.filter { $0.state == .running }.count == expected)
        let request = executor.waiting.removeFirst()
        if request.step.kind == .translate { branchesLeft -= 1 }
        request.reply.resume()
      }
      _ = try await task.value
      precondition(run.status == .completed && executor.started == total)
    }
    print("PASS: Flow parallel step default, saved limits, slot refill and branch inputs")
  }

  @MainActor static func verifySavedOutputs(in directory: URL) async throws {
    @MainActor final class Executor: WorkflowStepExecutor {
      var calls: [WorkflowStepDefinition] = []
      var failure = false
      var suspend = false
      func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
        calls.append(input.step)
        if suspend { try await Task.sleep(for: .seconds(30)) }
        if failure { throw FilmStudioError.toolError("Test error") }
        if input.step.kind == .rewrite { return StepExecutionOutput(text: "Text version \(calls.count)") }
        let movie = GeneratedMediaPayload(kind: .video, title: input.step.title, sourceURL: nil,
          rawData: Data("movie \(calls.count)".utf8), fileExtension: "mp4", mimeType: "video/mp4",
          source: .filmStudio, durationSeconds: 10, filmStudioDocumentID: "film", filmStudioAssetID: "remotion:take")
        return StepExecutionOutput(text: input.upstreamText, mediaAssets: [movie], externalFilmID: "film")
      }
      func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
        preconditionFailure("No remote job")
      }
    }
    let url = directory.appending(path: "output.store")
    let store = StudioPersistence.makeContainer(url: url)
    let context = store.container.mainContext
    let executor = Executor()
    let engine = WorkflowExecutionEngine(context: context, executor: executor, mediaDirectory: directory)
    let flow = Workflow(name: "Preserve")
    let draft = ContentDraft(originalText: "Article", workflowID: flow.id, enabledPlatforms: [.youtube])
    context.insert(draft)
    context.insert(flow)
    var video = WorkflowStepDefinition(kind: .generateVideo, title: "Mandarin", orderIndex: 1)
    video.agentMotion = true
    let source = WorkflowStepDefinition(kind: .originalText)
    func save(_ number: Int) {
      flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: number, steps: [source, video]))
      flow.currentVersionNumber = number
    }
    save(1)
    let run = try engine.createRun(for: draft, workflow: flow, baseSteps: [source, video])
    func execute(_ scope: WorkflowExecutionScope) async throws {
      try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: scope)
    }
    try await execute(.resume)
    let result = run.result(for: video.id)!
    let original = result.outputMediaAssetIDs
    precondition(original.count == 1)
    video.requiresReview = true
    save(2)
    try engine.applyLatestSettings(to: run, draft: draft, workflow: flow)
    try await execute(.resume)
    precondition(executor.calls.count == 1 && result.state == .needsReview && result.outputMediaAssetIDs == original)
    engine.approveReviewStep(in: run, stepID: video.id)
    video.instructions = "Different colours"
    save(3)
    try engine.applyLatestSettings(to: run, draft: draft, workflow: flow)
    try await execute(.resume)
    precondition(run.status == .paused && engine.outputConflict?.settingsChanged == true && result.outputMediaAssetIDs == original)
    try await execute(.keep(engine.outputConflict!))
    precondition(executor.calls.count == 1 && result.outputMediaAssetIDs == original)
    engine.approveReviewStep(in: run, stepID: video.id)
    try await execute(.resume)
    precondition(engine.outputConflict == nil && executor.calls.count == 1)
    executor.failure = true
    try await execute(.replace(step: video.id, refinement: nil))
    precondition(result.state == .failed && result.outputMediaAssetIDs == original)
    executor.failure = false
    executor.suspend = true
    let task = Task { @MainActor in try await execute(.replace(step: video.id, refinement: nil)) }
    while result.state != .running { await Task.yield() }
    precondition(result.outputMediaAssetIDs == original)
    task.cancel()
    try await task.value
    precondition(run.status == .stopped && result.outputMediaAssetIDs == original)
    executor.suspend = false
    try await execute(.resume)
    precondition(result.state == .needsReview && result.offersRerun && executor.calls.count == 3)
    try await execute(.replace(step: video.id, refinement: "Polish"))
    precondition(result.outputMediaAssetIDs != original && executor.calls.last!.instructions.contains("Polish"))
    let updated = result.outputMediaAssetIDs
    let assets = try context.fetch(FetchDescriptor<MediaAsset>())
    precondition(assets.count == 2 && assets.allSatisfy { $0.fileExists(in: directory) })
    // Reproduce a stopped attempt from versions that removed the result's links at start.
    result.outputMediaAssetIDs = []
    result.completedAt = nil
    result.startedAt = .now
    result.state = .waiting
    result.inputVersionHash = ""
    result.externalFilmID = nil
    run.status = .stopped
    try await execute(.resume)
    precondition(result.state == .needsReview && result.outputMediaAssetIDs == updated && executor.calls.count == 4)
    video.instructions = "Change the ending"
    save(4)
    try engine.applyLatestSettings(to: run, draft: draft, workflow: flow)
    try await execute(.resume)
    precondition(engine.outputConflict?.stepID == video.id && result.outputMediaAssetIDs == updated)
    let edit = GeneratedMediaPayload(kind: .video, title: video.title, sourceURL: nil,
      rawData: Data("edited".utf8), fileExtension: "mp4", mimeType: "video/mp4", source: .filmStudio,
      durationSeconds: 10, filmStudioDocumentID: "film", filmStudioAssetID: "remotion:edit")
    try engine.applyRevision(StepExecutionOutput(text: "Article", mediaAssets: [edit]), to: video.id, in: run)
    try await execute(.resume)
    precondition(engine.outputConflict == nil && result.outputMediaAssetIDs != updated && executor.calls.count == 4)
    let other = WorkflowStepDefinition(kind: .rewrite)
    let textRun = try engine.createRun(for: draft, workflow: nil, baseSteps: [other])
    try await engine.execute(run: textRun, originalText: "Draft", storageHealth: .persistent)
    let first = textRun.result(for: other.id)!.outputText
    try await engine.execute(run: textRun, originalText: "Draft", storageHealth: .persistent,
                             scope: .replace(step: nil, refinement: "Make it shorter"))
    let prompt = executor.calls.last!.instructions
    precondition(prompt.contains(first) && prompt.contains("Make it shorter") && textRun.result(for: other.id)!.outputText != first)
    print("PASS: video review, mismatches, keep, failed and cancelled replacement, detached video recovery and flow refinement")
  }

  @MainActor static func verifyRunControls(in directory: URL) async throws {
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "controls.store"))
    let context = store.container.mainContext
    let executor = MockStepExecutor(sourceFileURL: directory)
    let engine = WorkflowExecutionEngine(context: context, executor: executor)
    let draft = ContentDraft(title: "Controls", originalText: "Start", enabledPlatforms: [.x, .linkedin])
    context.insert(draft)
    let source = WorkflowStepDefinition(kind: .originalText)
    let split = WorkflowStepDefinition(kind: .splitByPlatform, orderIndex: 1, splitPlatforms: [.x, .linkedin])
    let rewrite = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .x, orderIndex: 0)
    let compose = WorkflowStepDefinition(kind: .compose, branchPlatform: .x, orderIndex: 1)
    let sibling = WorkflowStepDefinition(kind: .rewrite, branchPlatform: .linkedin, orderIndex: 0)
    let steps = [source, split, rewrite, compose, sibling]
    let run = try engine.createRun(for: draft, workflow: nil, baseSteps: WorkflowGraphBuilder.addingComposePosts(to: steps))
    await executor.setOffline(rewrite.id)
    let posts = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    let untouched = posts.first { $0.platform == .linkedin }!
    untouched.caption = "Manual edit"
    precondition(run.status == .failed && !run.canRerunStep(compose.id))
    let failed = run.result(for: rewrite.id)!
    failed.externalJobID = "failed-job"
    await executor.setOffline(nil)
    let before = await executor.executedStepIDs.count
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .failedOnly)
    let retries = await executor.executedStepIDs.dropFirst(before)
    precondition(Array(retries) == [rewrite.id, compose.id] && failed.externalJobID == nil && failed.state == .completed)
    precondition(run.status == .completed && run.result(for: compose.id)?.state == .completed)
    precondition(untouched.caption == "Manual edit")
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(run.status == .completed)
    let count = await executor.executedStepIDs.count
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .step(rewrite.id))
    let calls = await executor.executedStepIDs.dropFirst(count)
    precondition(Array(calls) == [rewrite.id, compose.id] && run.result(for: compose.id)?.state == .completed)
    precondition(run.status == .completed && run.completedAt != nil && run.result(for: sibling.id)?.state == .completed)
    try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent, scope: .step(compose.id))
    precondition(run.status == .completed)

    let independent = WorkflowStepDefinition(kind: .translate, branchPlatform: .x, orderIndex: 2, dependsOnPrevious: false)
    let finish = WorkflowStepDefinition(kind: .compose, branchPlatform: .x, orderIndex: 3)
    // Deliberately store the steps out of order. The row indices determine execution.
    let mixed = [finish, independent] + steps
    let bypass = WorkflowGraphBuilder.connections(for: independent, in: mixed)
    precondition(bypass.previous?.id == compose.id && bypass.input?.id != compose.id && bypass.skipsPrevious)
    precondition(bypass.canChooseInput && bypass.input?.id == bypass.start?.id && bypass.consumers.map(\.id) == [finish.id])
    let skipped = WorkflowGraphBuilder.connections(for: compose, in: mixed)
    precondition(skipped.input?.id == rewrite.id && !skipped.skipsPrevious && skipped.consumers.isEmpty)
    let flow = Workflow(name: "Resume")
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: mixed))
    context.insert(flow)
    let ordered = try engine.createRun(for: draft, workflow: flow, baseSteps: mixed)
    precondition(ordered.frozenSteps.first { $0.id == independent.id }?.usesPreviousOutput == false)
    precondition(ordered.frozenSteps.first { $0.id == rewrite.id }?.usesPreviousOutput == true)
    let offset = await executor.executedStepIDs.count
    try await engine.execute(run: ordered, originalText: "Start", storageHealth: .persistent)
    let sequence = await executor.executedStepIDs.dropFirst(offset).filter { $0 != sibling.id }
    precondition(sequence == [rewrite.id, compose.id, independent.id, finish.id])
    precondition(ordered.result(for: finish.id)?.outputText == "[JA] Start")
    let again = await executor.executedStepIDs.count
    try await engine.execute(run: ordered, originalText: "Start", storageHealth: .persistent, scope: .step(compose.id))
    let suffix = await executor.executedStepIDs.dropFirst(again)
    precondition(Array(suffix) == [compose.id, independent.id, finish.id])
    let sharedStart = await executor.executedStepIDs.count
    try await engine.execute(run: ordered, originalText: "Changed", storageHealth: .persistent, scope: .step(source.id))
    let fanout = await executor.executedStepIDs.dropFirst(sharedStart)
    precondition(fanout.count == 5 && fanout.contains(sibling.id))
    precondition(ordered.result(for: finish.id)?.outputText == "[JA] Changed")
    await executor.setOffline(rewrite.id)
    let failedStart = await executor.executedStepIDs.count
    try await engine.execute(run: ordered, originalText: "Changed", storageHealth: .persistent, scope: .step(rewrite.id))
    let attempted = await executor.executedStepIDs.dropFirst(failedStart)
    precondition(Array(attempted) == [rewrite.id, independent.id, finish.id])
    precondition(ordered.result(for: compose.id)?.state == .outdated && ordered.status == .failed)
    precondition(ordered.canRerunStep(independent.id) && !ordered.canRerunStep(compose.id))
    await executor.setOffline(nil)
    // A stopped run can have failures alongside successful, independent steps.
    ordered.status = .stopped
    draft.originalText = "Changed"
    let resultID = ordered.result(for: rewrite.id)!.id
    precondition(ordered.retryableFailures.map(\.stepID) == [rewrite.id])
    var latest = mixed
    let index = latest.firstIndex { $0.id == rewrite.id }!
    latest[index].instructions = "Use the latest settings"
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 2, steps: latest))
    flow.currentVersionNumber = 2
    try engine.applyLatestSettings(to: ordered, draft: draft, workflow: flow)
    let resumeStart = await executor.executedStepIDs.count
    try await engine.execute(run: ordered, originalText: draft.originalText, storageHealth: .persistent, scope: .resume)
    precondition(engine.outputConflict?.stepID == rewrite.id && ordered.status == .paused)
    try await engine.execute(run: ordered, originalText: draft.originalText, storageHealth: .persistent,
                             scope: .replace(step: rewrite.id, refinement: nil))
    let resumed = await executor.executedStepIDs.dropFirst(resumeStart)
    precondition(Array(resumed) == [rewrite.id], "A matching downstream result is still valid")
    precondition(ordered.status == .completed && ordered.workflowVersionNumber == 2)
    precondition(ordered.result(for: rewrite.id)?.id == resultID)
    precondition(ordered.result(for: rewrite.id)?.configFingerprint == latest[index].configurationFingerprint)
    // Retry must refresh an edited prerequisite without rerunning the independent suffix.
    await executor.setOffline(compose.id)
    try await engine.execute(run: ordered, originalText: draft.originalText, storageHealth: .persistent, scope: .step(compose.id))
    await executor.setOffline(nil)
    latest[index].instructions = "Change the upstream step"
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 3, steps: latest))
    flow.currentVersionNumber = 3
    try engine.applyLatestSettings(to: ordered, draft: draft, workflow: flow)
    precondition(ordered.result(for: rewrite.id)?.state == .outdated)
    let retryStart = await executor.executedStepIDs.count
    try await engine.execute(run: ordered, originalText: draft.originalText, storageHealth: .persistent, scope: .failedOnly)
    precondition(engine.outputConflict?.stepID == rewrite.id && ordered.status == .paused)
    try await engine.execute(run: ordered, originalText: draft.originalText, storageHealth: .persistent,
                             scope: .replace(step: rewrite.id, refinement: nil))
    let retried = await executor.executedStepIDs.dropFirst(retryStart)
    precondition(Array(retried) == [rewrite.id, compose.id] && ordered.status == .completed)
    precondition(ordered.result(for: rewrite.id)?.configFingerprint == latest[index].configurationFingerprint)
    // An incompatible change must leave the job and its original settings attached.
    ordered.status = .interrupted
    ordered.result(for: compose.id)?.state = .interrupted
    ordered.result(for: compose.id)?.externalJobID = "pending-job"
    flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 4, steps: mixed))
    flow.currentVersionNumber = 4
    do {
      try engine.applyLatestSettings(to: ordered, draft: draft, workflow: flow)
      preconditionFailure("A pending job cannot silently switch inputs")
    } catch WorkflowEngineError.incompatibleFlow {}
    precondition(ordered.workflowVersionNumber == 3 && ordered.result(for: compose.id)?.externalJobID == "pending-job")
    print("PASS: Resume and Retry use latest settings, preserve independent work and protect pending jobs")
    let moved = WorkflowGraphBuilder.reorderedGroup(moving: finish.id, to: rewrite, in: mixed)!
    precondition(moved.map(\.id) == [finish.id, rewrite.id, compose.id, independent.id])
    precondition(moved.map(\.orderIndex) == [0, 1, 2, 3])
    precondition(WorkflowGraphBuilder.reorderedGroup(moving: sibling.id, to: rewrite, in: mixed) == nil)
    precondition(WorkflowGraphBuilder.reorderedGroup(moving: source.id, to: split, in: mixed) == nil)
    precondition(WorkflowGraphBuilder.reorderedGroup(moving: finish.id, to: independent, in: moved)?.last?.id == finish.id)

    let fresh = try engine.createRun(for: draft, workflow: nil, baseSteps: steps)
    precondition(draft.latestRunID == fresh.id && run.id != fresh.id && run.status == .completed)
    await executor.setSlowStep(rewrite.id)
    let task = Task { @MainActor in
      try await engine.execute(run: fresh, originalText: draft.originalText, storageHealth: .persistent).isEmpty
    }
    while fresh.result(for: rewrite.id)?.state == .waiting { await Task.yield() }
    task.cancel()
    let stopped = try await task.value
    precondition(stopped && fresh.status == .stopped && fresh.completedAt == nil)
    precondition(fresh.result(for: rewrite.id)?.outputText == "" && fresh.result(for: compose.id)?.state == .waiting)
    precondition(fresh.stepResults.allSatisfy { $0.state != .running && $0.state != .failed })
    await executor.setSlowStep(nil)
    try await engine.execute(run: fresh, originalText: draft.originalText, storageHealth: .persistent)
    precondition(fresh.status == .completed)
    await executor.setInterruptCloud(rewrite.id)
    try await engine.execute(run: fresh, originalText: draft.originalText, storageHealth: .persistent, scope: .step(rewrite.id))
    precondition(fresh.status == .interrupted)
    try await engine.execute(run: fresh, originalText: draft.originalText, storageHealth: .persistent, scope: .step(rewrite.id))
    precondition(fresh.result(for: rewrite.id)?.externalJobID == "job_42")
    precondition(fresh.result(for: compose.id)?.state == .completed && fresh.status == .completed)
    print("PASS: fresh flow, cascading retries, job recovery, stop and resume")
  }

  @MainActor static func verifyIndependentDraftSelections() {
    let first = ContentDraft(title: "First", workflowID: UUID())
    let second = ContentDraft(title: "Second", workflowID: UUID())
    let third = ContentDraft(title: "Third")
    var selections = StudioDraftSelections()
    selections.reconcile(with: [first, second, third])
    selections.selectDraft(second)
    selections.editor = .flows
    precondition(selections.active.draftID == first.id)
    precondition(selections.active.workflowID == first.selectedWorkflowID)

    selections.selectFlowDraft(third)
    selections.reconcile(with: [second, first, third])
    precondition(selections.active.draftID == third.id)
    precondition(selections.active.workflowID == first.selectedWorkflowID)
    selections.selectComposerDraft(first)
    selections.mediaDraftID = first.id
    selections.analyticsDraftID = third.id
    precondition(selections.active.draftID == first.id)
    precondition(selections.flows.draftID == third.id && selections.drafts.draftID == second.id)
    selections.selectComposerDraft(third)
    selections.editor = .drafts
    precondition(selections.active.draftID == second.id)
    precondition(selections.active.workflowID == second.selectedWorkflowID)

    selections.reconcile(with: [first, second])
    precondition(selections.flows.draftID == first.id && selections.drafts.draftID == second.id)
    precondition(selections.composer.draftID == second.id && selections.analyticsDraftID == nil)
    precondition(selections.mediaDraftID == first.id)
    selections.reconcile(with: [])
    precondition(selections.mediaDraftID == nil)
    precondition(selections.flows.draftID == nil && selections.drafts.draftID == nil)
    selections.reconcile(with: [third])
    precondition(selections.flows.draftID == third.id && selections.drafts.draftID == third.id)
  }

  /// New installs get the tour only. Updates get the tour, then cards, and each card once.
  static func verifyIntroductions() {
    let slugs = WhatsNewFeature.all.map(\.slug)
    precondition(!slugs.isEmpty && Set(slugs).count == slugs.count)

    func launch(_ store: UserDefaults) -> [String]? {
      switch IntroSheet.atLaunch(store: store) {
      case nil: nil
      case .welcome: ["welcome"]
      case .whatsNew(let features): features.map(\.slug)
      }
    }
    func withStore(_ body: (UserDefaults) -> Void) {
      let suite = "app.rxlab.finetext.tests." + UUID().uuidString
      let store = UserDefaults(suiteName: suite)!
      body(store)
      store.removePersistentDomain(forName: suite)
    }

    withStore { store in
      precondition(launch(store) == ["welcome"])
      store.set(Data(), forKey: DefaultsKey.preferences)
      store.set(true, forKey: DefaultsKey.hasSeenWelcome)
      precondition(launch(store) == nil, "A new install shouldn't see cards after the tour")
    }
    withStore { store in
      store.set(Data(), forKey: DefaultsKey.preferences)
      precondition(launch(store) == ["welcome"])
      store.set(true, forKey: DefaultsKey.hasSeenWelcome)
      precondition(launch(store) == slugs)
      WhatsNewFeature.markSeen([WhatsNewFeature.all[0]], in: store)
      precondition(launch(store) == Array(slugs.dropFirst()))
      WhatsNewFeature.markSeen(WhatsNewFeature.all, in: store)
      precondition(launch(store) == nil)
    }
  }

  @MainActor static func verifyWorkspaceIsolation(in directory: URL) throws {
    let userURL = directory.appending(path: "user.store")
    let normal = FineTextSession(arguments: ["FineText"])
    precondition(normal == .normal)
    let originalID = UUID()
    do {
      let user = StudioPersistence.openWorkspace(for: normal, userStoreURL: userURL)
      precondition(user.health.isPersistent)
      let context = user.container.mainContext
      let accounts = try context.fetch(FetchDescriptor<PublishingAccount>())
      let workflows = try context.fetch(FetchDescriptor<Workflow>())
      precondition(accounts.isEmpty && workflows.isEmpty)
      let draft = ContentDraft(title: "Keep me", originalText: "Personal text")
      draft.id = originalID
      context.insert(draft)
      let flow = Workflow(name: "My flow")
      context.insert(flow)
      let steps = StarterFlows.quickSocialPostSteps()
      flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 1, steps: steps))
      let account = PublishingAccount(platform: .x, handle: "@test", displayName: "Test")
      context.insert(account)
      try context.save()
      try context.transaction {
        context.delete(account)
        flow.versions.append(WorkflowVersion(workflowID: flow.id, versionNumber: 2, steps: Array(steps.dropLast())))
        flow.currentVersionNumber = 2
        flow.isDeleted = true
      }
    }

    for flag in ["-FineTextDemo", "-FineTextUITesting", "-FineTextCaptureDir",
                 "-FineTextDestination", "-FineTextAppearance", "-FineTextInsightPreview"] {
      let session = FineTextSession(arguments: ["FineText", flag])
      precondition(session == .demo)
      let demo = StudioPersistence.openWorkspace(for: session, userStoreURL: userURL)
      let context = demo.container.mainContext
      let accounts = try context.fetch(FetchDescriptor<PublishingAccount>())
      let flows = try context.fetch(FetchDescriptor<Workflow>())
      let drafts = try context.fetch(FetchDescriptor<ContentDraft>())
      let compositions = try context.fetch(FetchDescriptor<PlatformComposition>())
      let liveAccounts = try StudioPersistence.accounts(in: context, session: .normal)
      let livePosts = try StudioPersistence.posts(in: context, session: .normal)
      let demoPosts = try StudioPersistence.posts(in: context, session: session)
      precondition(liveAccounts.isEmpty && livePosts.isEmpty && demoPosts.count == 20)
      precondition(accounts.count == 9 && accounts.allSatisfy(\.isSimulated))
      precondition(flows.count == 5 && flows.allSatisfy(\.isStarter))
      precondition(drafts.count == 1 && drafts[0].id != originalID && compositions.count == 3)
      precondition(demoPosts.filter { $0.draftID == drafts[0].id }.count == 4)
      let overview = try ReportSubject.draft(drafts[0].id).saved(in: context)
      precondition(overview?.comparablePostCount == 3 && overview?.excludedPostCount == 1)
      context.delete(accounts[0])
      try context.save()
    }

    let empty = FineTextSession(arguments: ["FineText", "-FineTextEmptyWorkspace", "-FineTextDestination", "flows"])
    precondition(empty == .empty)
    let preview = StudioPersistence.openWorkspace(for: empty, userStoreURL: userURL)
    let emptyDrafts = try preview.container.mainContext.fetchCount(FetchDescriptor<ContentDraft>())
    precondition(emptyDrafts == 0)

    let reopened = StudioPersistence.openWorkspace(for: normal, userStoreURL: userURL)
    precondition(reopened.health.isPersistent)
    let context = reopened.container.mainContext
    let accounts = try context.fetch(FetchDescriptor<PublishingAccount>())
    let flows = try context.fetch(FetchDescriptor<Workflow>())
    let drafts = try context.fetch(FetchDescriptor<ContentDraft>())
    let posts = try context.fetch(FetchDescriptor<PublishedPost>())
    let compositions = try context.fetch(FetchDescriptor<PlatformComposition>())
    precondition(accounts.isEmpty && posts.isEmpty && compositions.isEmpty)
    precondition(flows.count == 1 && flows[0].isDeleted && flows[0].versions.count == 2)
    precondition(flows[0].currentVersion?.steps.count == StarterFlows.quickSocialPostSteps().count - 1)
    precondition(drafts.count == 1 && drafts[0].id == originalID && drafts[0].originalText == "Personal text")
    print("PASS: demo isolation and persisted deletions")
  }

  @MainActor static func verifyAccountRouting(in directory: URL) async throws {
    let url = directory.appending(path: "accounts.store")
    do {
      let initial = StudioPersistence.makeContainer(url: url)
      precondition(initial.health.isPersistent)
      let context = initial.container.mainContext
      let work = PublishingAccount(platform: .threads, handle: "@work", displayName: "Team",
                                   alias: " Studio ", remoteAccountID: "work", isSimulated: true)
      let personal = PublishingAccount(platform: .threads, handle: "@me", displayName: "Alex",
                                       remoteAccountID: "me", isSimulated: true)
      context.insert(work)
      context.insert(personal)
      try context.save()
    }
    let reopened = StudioPersistence.makeContainer(url: url)
    precondition(reopened.health.isPersistent)
    let context = reopened.container.mainContext
    let accounts = try context.fetch(FetchDescriptor<PublishingAccount>())
    let work = accounts.first { $0.remoteAccountID == "work" }!
    let personal = accounts.first { $0.remoteAccountID == "me" }!
    precondition(work.accountLabel == "Studio · @work" && personal.accountLabel == "@me")
    precondition(work.keychainAccessTokenKey != personal.keychainAccessTokenKey)
    precondition(accounts.publishingAccount(for: .threads, id: nil) == nil)
    precondition([personal].publishingAccount(for: .threads, id: nil)?.id == personal.id)
    precondition([personal].publishingAccount(for: .threads, id: work.id) == nil)
    precondition(accounts.publishingAccount(for: .x, id: personal.id) == nil)
    let auth = OAuthAuthorizationResult(platform: .threads, remoteAccountID: "work", handle: "@renamed",
      displayName: "New name", accountKind: "Creator",
      grantedScopes: [], publishingPermission: .direct, analyticsPermission: .active)
    work.isSimulated = false
    try auth.validateIdentity(in: accounts, renewing: work)
    do {
      try auth.validateIdentity(in: accounts)
      preconditionFailure("Duplicate provider identity")
    } catch SocialOAuthError.providerError {}
    do {
      try auth.validateIdentity(in: [personal], renewing: personal)
      preconditionFailure("Renewal must not replace the linked identity")
    } catch SocialOAuthError.providerError {}
    work.isSimulated = true

    let service = PublishingService(context: context)
    let comp = PlatformComposition(draftID: UUID(), platform: .threads, caption: "One caption")
    context.insert(comp)
    precondition(service.validate(composition: comp, mediaAssets: [], account: nil).first?.severity == .blocker)
    func publish(_ account: PublishingAccount) async throws -> (PublicationAttempt, PublishedPost?) {
      try await service.publish(composition: comp, mediaAssets: [], account: account,
                                workflowName: "Routing", workflowVersionNumber: 1, storageHealth: .persistent)
    }
    comp.accountID = work.id
    let (first, post) = try await publish(work)
    precondition(post?.accountID == work.id && post?.accountHandle == "@work")
    comp.accountID = personal.id
    do {
      _ = try await publish(work)
      preconditionFailure("A changed selection must invalidate confirmation")
    } catch PublishingError.missingAccount {}
    let (second, otherPost) = try await publish(personal)
    precondition(second.id != first.id && otherPost?.accountID == personal.id)
    comp.accountID = work.id
    let (repeatAttempt, _) = try await publish(work)
    precondition(repeatAttempt.id == first.id)
    let metrics = PerformanceTrackingService(context: context)
    let count = await metrics.refreshDuePosts(posts: [post!], accounts: [personal], manual: true)
    precondition(count == 0 && post!.snapshots.isEmpty)
    print("PASS: persisted aliases, identity checks, per-account publishing, receipts and analytics")
  }

  @MainActor private static func verifyDraftImages(_ png: Data, file: URL, directory: URL) throws {
    _ = NSApplication.shared
    // The same attachment should reflow with the text column, including after hitting the height cap.
    let landscape = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 9, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!.representation(using: .png, properties: [:])!
    let storage = NSTextStorage(attributedString: DraftEditorDocument.image(landscape, block: .body)!)
    let layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    let container = NSTextContainer(containerSize: NSSize(width: 458, height: 2000))
    container.lineFragmentPadding = 5
    layout.addTextContainer(container)
    for size in [NSSize(width: 448, height: 252), NSSize(width: 752, height: 423),
                 NSSize(width: 800, height: 440), NSSize(width: 320, height: 180)] {
      container.containerSize.width = size.width + 2 * container.lineFragmentPadding
      layout.ensureLayout(for: container)
      precondition(layout.attachmentSize(forGlyphAt: 0) == size)
    }
    storage.addAttribute(.paragraphStyle, value: DraftMarkdown.paragraphStyle(for: .codeBlock),
                         range: NSRange(location: 0, length: 1))
    layout.ensureLayout(for: container)
    precondition(layout.attachmentSize(forGlyphAt: 0) == NSSize(width: 296, height: 166.5))
    precondition(DraftEditorDocument(storage).images.values.first == landscape)

    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let editor = RichDraftTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 400))
    editor.isRichText = true
    editor.importsGraphics = false
    editor.textStorage!.setAttributedString(DraftMarkdown.attributedString(fromMarkdown: "Before replace after"))
    editor.setSelectedRange(NSRange(location: 7, length: 7))
    board.setString("alternate clipboard text", forType: .string)
    board.setData(png, forType: .png)
    precondition(editor.pasteContents(of: board))
    precondition(editor.string == "Before \u{FFFC} after" && editor.selectedRange().location == 8)
    editor.setSelectedRange(NSRange(location: 7, length: 1))
    precondition(editor.writeSelection(to: board, types: [.string]))
    precondition(board.data(forType: .png) == png && board.data(forType: .tiff) != nil)
    editor.selectAll(nil)
    editor.toggleInlineStyle(\.isBold)
    editor.applyBlockStyle(.blockquote)
    editor.clearSelectionFormatting()
    let saved = DraftEditorDocument(editor.textStorage!)
    precondition(saved.images.count == 1 && saved.images.values.first == png)
    precondition(editor.writeSelection(to: board, types: [.string]))
    precondition(board.string(forType: .string) == "Before  after" && board.data(forType: .rtfd) != nil)
    editor.string = ""
    precondition(editor.pasteContents(of: board))
    precondition(editor.string == "Before \u{FFFC} after")
    precondition(DraftEditorDocument(editor.textStorage!).images == saved.images)
    precondition(FineTextSession.current == .empty)
    let legacy = ContentDraft(originalText: saved.markdown)
    legacy.inlineImagesData = try PropertyListEncoder().encode(saved.images)
    precondition(legacy.inlineImages == saved.images)
    let store = directory.appending(path: "editor.store")
    do {
      let container = StudioPersistence.makeContainer(url: store)
      precondition(container.health.isPersistent)
      let draft = ContentDraft(originalText: saved.markdown)
      draft.replaceInlineImages(saved.images)
      let copy = draft.imageDirectory.appending(component: saved.images.keys.first! + ".png")
      let bytes = try Data(contentsOf: copy)
      precondition(bytes == png)
      container.container.mainContext.insert(draft)
      try container.container.mainContext.save()
    }
    let reopened = StudioPersistence.makeContainer(url: store)
    let draft = try reopened.container.mainContext.fetch(FetchDescriptor<ContentDraft>()).first!
    precondition(draft.plainText == "Before  after" && draft.textMarkdown == draft.plainText)
    precondition(draft.exportMarkdown().contains("data:image/png;base64," + png.base64EncodedString()))
    let rendered = DraftEditorDocument(markdown: draft.originalText, images: draft.inlineImages).render()
    precondition(rendered.string == editor.string && DraftEditorDocument(rendered).images == saved.images)
    editor.setSelectedRange(NSRange(location: 7, length: 1))
    editor.deleteBackward(nil)
    precondition(DraftEditorDocument(editor.textStorage!).images.isEmpty)
    board.clearContents()
    let source = directory.appending(path: "disposable-source.png")
    try FileManager.default.copyItem(at: file, to: source)
    board.writeObjects([source as NSURL])
    precondition(editor.pasteContents(of: board))
    let pasted = DraftEditorDocument(editor.textStorage!)
    precondition(pasted.images.values.first == png)
    draft.originalText = pasted.markdown
    draft.replaceInlineImages(pasted.images)
    try reopened.container.mainContext.save()
    board.clearContents()
    try FileManager.default.removeItem(at: source)
    let managed = draft.imageDirectory.appending(component: pasted.images.keys.first! + ".png")
    let managedBytes = try Data(contentsOf: managed)
    precondition(managedBytes == png)
    precondition(!FileManager.default.fileExists(atPath: draft.imageDirectory.appending(component: saved.images.keys.first! + ".png").path))
    let restored = StudioPersistence.makeContainer(url: store)
    let restoredDraft = try restored.container.mainContext.fetch(FetchDescriptor<ContentDraft>()).first!
    let restoredText = DraftEditorDocument(markdown: restoredDraft.originalText, images: restoredDraft.inlineImages).render()
    precondition(DraftEditorDocument(restoredText).images == pasted.images)
    precondition(restoredDraft.exportMarkdown().contains("data:image/png;base64," + png.base64EncodedString()))
    restoredDraft.originalText = restoredDraft.textMarkdown
    restoredDraft.replaceInlineImages([:])
    precondition(!FileManager.default.fileExists(atPath: managed.path))
    precondition(restoredDraft.inlineImagesData == nil)
    board.setString("**bold**", forType: .string)
    editor.selectAll(nil)
    precondition(editor.pasteContents(of: board) && editor.string == "bold")
    precondition(DraftMarkdown.markdown(from: editor.textStorage!) == "**bold**")
    print("PASS: draft image paste, copy, mixed selections, formatting, persistence, export and deletion")
  }

  @MainActor static func verifyPublishedLinks(in directory: URL) async throws {
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "published-links.store")).container
    let context = store.mainContext
    let service = PublishingService(context: context)
    let draft = ContentDraft(title: "Launch")
    let second = ContentDraft(title: "Launch")
    context.insert(draft)
    context.insert(second)
    let composition = PlatformComposition(draftID: draft.id, runID: UUID(), platform: .x, caption: "Browser test")
    let video = PlatformComposition(draftID: draft.id, platform: .youtube, title: "Launch film")
    let sibling = PlatformComposition(draftID: second.id, platform: .x, caption: "Other draft")
    let email = PlatformComposition(draftID: draft.id, platform: .gmail)
    let choices = [composition, video, sibling, email]
    for item in choices { context.insert(item) }
    let grouped = PublishedLink.postsByDraft(choices)
    precondition(grouped[draft.id]?.map(\.id) == [composition.id, video.id])
    precondition(grouped[second.id]?.map(\.id) == [sibling.id])
    let account = PublishingAccount(platform: .x, handle: "@demo", displayName: "Demo", isSimulated: true)
    context.insert(account)
    let link = PublishedLink(" https://x.com/demo/status/123/photo/1?s=20 ", platform: .x)!
    precondition(link.remoteID == "123")
    precondition(PublishedLink("https://youtu.be/v-ID", platform: .youtube)?.remoteID == "v-ID")
    precondition(PublishedLink("https://www.youtube.com/watch?v=abc&t=1", platform: .youtube)?.remoteID == "abc")
    let instagram = PublishedLink("https://instagram.com/p/abc/", platform: .instagram)!
    precondition(instagram.remoteID == nil)
    precondition(PublishedLink("https://www.threads.net/intent/post?text=hello", platform: .threads) == nil)
    precondition(PublishedLink("https://www.linkedin.com/feed/?shareActive=true", platform: .linkedin) == nil)
    precondition(PublishedLink("https://www.facebook.com/permalink.php?story_fbid=77_99", platform: .facebook)?.remoteID == "77_99")
    precondition(PublishedLink("https://www.linkedin.com/feed/update/urn:li:share:42/", platform: .linkedin)?.remoteID == "urn:li:share:42")
    precondition(PublishedLink("https://www.tiktok.com/@demo/video/123", platform: .tiktok)?.remoteID == "123")
    precondition(PublishedLink("https://threads.net/@u/post/abc", platform: .threads, apiID: "321")?.remoteID == "321")
    precondition(PublishedLink("https://threads.net/@u/post/abc", platform: .threads, apiID: "a?b") == nil)
    for bad in ["", "http://x.com/u/status/1", "https://u@x.com/u/status/1", "https://x.com/compose/post",
                "https://fakex.com/u/status/1", "https://youtube.com/watch?v=123"] {
      precondition(PublishedLink(bad, platform: .x) == nil)
    }
    let date = Date.now.addingTimeInterval(-7200)
    let post = try service.attachLivePostURL(link, for: composition, account: nil, workflowName: "Launch",
                                             workflowVersionNumber: 3, publishedAt: date)
    precondition(post.draftID == composition.draftID && post.runID == composition.runID && post.compositionID == composition.id)
    precondition(post.analyticsState == .unavailable && post.manualAudienceMetric == .impressions)
    precondition(composition.isLockedAfterPublish && !composition.selectedForPublish)
    precondition(composition.approvedContentHash == composition.contentHash && post.approvedContentHash == composition.approvedContentHash)
    precondition(post.attemptID == nil && post.publishedAt == date && service.fetchAttempts(for: composition.id).isEmpty)
    precondition(!video.isLockedAfterPublish && !sibling.isLockedAfterPublish)
    try service.recordAudience(90, for: post, capturedAt: date.addingTimeInterval(600))
    let earlier = post.manualCounts[0]
    earlier.manualEntryID = nil // Legacy count from before entry IDs were saved.
    let earlierDate = earlier.capturedAt
    let key = UUID()
    try service.recordAudience(42, for: post, entryID: key)
    try service.recordAudience(42, for: post, entryID: key)
    precondition(post.manualCounts.count == 2 && post.manualCounts.first?.manualEntryID == key)
    try service.recordAudience(0, for: post, correcting: earlier)
    precondition(earlier.capturedAt == earlierDate && post.latestSnapshot?.value(for: .impressions) == 42)
    do {
      try service.recordAudience(-1, for: post, correcting: earlier)
      preconditionFailure("Negative corrections must not be saved")
    } catch PublishedLinkError.invalidCount {}
    do {
      try service.recordAudience(-1, for: post)
      preconditionFailure("Negative counts must not be saved")
    } catch PublishedLinkError.invalidCount {}
    do {
      _ = try service.attachLivePostURL(PublishedLink("https://twitter.com/demo/status/123", platform: .x)!,
                                        for: sibling, account: nil, workflowName: "Browser", workflowVersionNumber: 1)
      preconditionFailure("Duplicate link")
    } catch PublishedLinkError.duplicate {}
    do {
      _ = try service.attachLivePostURL(PublishedLink("https://youtu.be/123", platform: .youtube)!,
                                        for: video, account: account, workflowName: "Browser", workflowVersionNumber: 1)
      preconditionFailure("Wrong analytics account")
    } catch PublishedLinkError.invalidAccount {}
    do {
      _ = try service.attachLivePostURL(link, for: video, account: nil, workflowName: "Launch", workflowVersionNumber: 3)
      preconditionFailure("A link must match the selected post’s platform")
    } catch PublishedLinkError.invalidSource {}
    precondition(!sibling.isLockedAfterPublish && sibling.selectedForPublish && sibling.approvedContentHash == nil)
    precondition(!video.isLockedAfterPublish && video.approvedContentHash == nil)
    let tracked = try service.attachLivePostURL(PublishedLink("https://x.com/demo/status/456", platform: .x)!,
                                               for: sibling, account: account, workflowName: "Launch", workflowVersionNumber: 3)
    precondition(sibling.isLockedAfterPublish && sibling.accountID == nil && !sibling.selectedForPublish)
    precondition(tracked.manualAudienceMetric == nil && tracked.analyticsState == .active && tracked.accountID == account.id)
    let performance = PerformanceTrackingService(context: context)
    let count = await performance.refreshDuePosts(posts: [post, tracked], accounts: [account], manual: true)
    precondition(count == 1 && tracked.latestSnapshot?.value(for: .impressions) != nil)
    let automatic = tracked.latestSnapshot!
    precondition(tracked.manualCounts.isEmpty)
    for invalid in [automatic, earlier] {
      do {
        try service.recordAudience(88, for: tracked, correcting: invalid)
        preconditionFailure("Automatic counts and other posts’ entries must be read-only")
      } catch PublishedLinkError.invalidCount {}
    }
    try service.recordAudience(123, for: tracked)
    let latest = tracked.manualCounts[0]
    let entryID = latest.manualEntryID
    try service.recordAudience(99, for: tracked, correcting: latest)
    precondition(tracked.manualCounts.count == 1 && latest.manualEntryID == entryID && latest.value(for: .impressions) == 99)
    let reader = ModelContext(store)
    let receipts = try reader.fetch(FetchDescriptor<PublishedPost>())
    let manual = receipts.first { $0.id == post.id }!
    precondition(manual.draftID == draft.id && manual.compositionID == composition.id && manual.caption == composition.outputCaption)
    precondition(receipts.count == 2 && manual.snapshots.count == 2 && manual.latestSnapshot?.value(for: .impressions) == 42)
    precondition(manual.sortedSnapshots.first?.value(for: .impressions) == 0 && manual.lastRefreshAttemptedAt == nil)
    precondition(manual.sortedSnapshots.first?.id == earlier.id && manual.sortedSnapshots.first?.capturedAt == earlierDate)
    precondition(manual.manualCounts.first?.manualEntryID == key)
    precondition(receipts.first { $0.id == tracked.id }?.manualCounts.first?.value(for: .impressions) == 99)
    let saved = try reader.fetch(FetchDescriptor<PlatformComposition>()).first { $0.id == composition.id }!
    precondition(saved.isLockedAfterPublish && saved.approvedContentHash == manual.approvedContentHash && !saved.selectedForPublish)
    let revision = saved.revisionNumber
    saved.prepareForEdit()
    saved.caption = "Next revision"
    try reader.save()
    precondition(saved.revisionNumber == revision + 1 && !saved.isLockedAfterPublish && saved.approvedContentHash == nil)
    precondition(manual.caption == "Browser test" && manual.approvedContentHash != saved.contentHash)
    print("PASS: browser post links, Composer publication and revision state, manual counts, duplicate protection and authorized analytics")
  }

  @MainActor static func verifyTrackingAccountChange(in directory: URL) async throws {
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "relink.store")).container
    let context = store.mainContext
    let service = PerformanceTrackingService(context: context)
    let old = PublishingAccount(platform: .x, handle: "@original", displayName: "Old", isSimulated: true)
    let post = PublishedPost(platform: .x, accountID: old.id, accountHandle: old.handle, title: "Test",
                             caption: "Published", publishedURL: "https://x.com/original/status/123", remotePostID: "123")
    context.insert(old)
    context.insert(post)
    let first = await service.refresh(post: post, account: old, manual: true)!
    let originalID = post.id
    let previousID = old.id
    context.delete(old)
    let replacement = PublishingAccount(platform: .x, handle: "@original", displayName: "New", isSimulated: true)
    context.insert(replacement)
    try context.save()
    let skipped = await service.refreshDuePosts(posts: [post], accounts: [replacement], manual: true)
    precondition(skipped == 0 && service.lastError != nil && post.accountID == previousID)
    try service.setTrackingPaused(true, for: post)
    for invalid in [
      PublishingAccount(platform: .youtube, handle: "@original", displayName: "Other", isSimulated: true),
      PublishingAccount(platform: .x, handle: "@expired", displayName: "Expired", analyticsPermission: .expired, isSimulated: true)
    ] {
      context.insert(invalid)
      do {
        try await service.changeTrackingAccount(for: post, to: invalid)
        preconditionFailure("Invalid account accepted")
      } catch PublishedLinkError.invalidAccount {}
      precondition(post.accountID == previousID)
    }
    try await service.changeTrackingAccount(for: post, to: replacement)
    let reader = ModelContext(store)
    let saved = try reader.fetch(FetchDescriptor<PublishedPost>())
    precondition(saved.count == 1 && saved[0].id == originalID && saved[0].accountID == replacement.id)
    precondition(saved[0].isTrackingPaused && saved[0].analyticsState == .active && saved[0].remotePostID == "123")
    precondition(saved[0].latestSnapshot?.id == first.id && saved[0].lastRefreshSucceededAt == first.capturedAt)
    try service.setTrackingPaused(false, for: post)
    let refreshed = await service.refreshDuePosts(posts: [post], accounts: [replacement], manual: true)
    precondition(refreshed == 1 && post.snapshots.count == 2 && service.lastError == nil)
    print("PASS: reconnecting preserves published post identity, pause state and snapshots, then refreshes")
  }

  @MainActor static func verifyTrackingPause(in directory: URL) async throws {
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "tracking-pause.store")).container
    let context = store.mainContext
    let account = PublishingAccount(platform: .x, handle: "@demo", displayName: "Demo", refreshPolicy: .auto, isSimulated: true)
    context.insert(account)
    func post(daysAgo: Double, id: String, account: PublishingAccount?) -> PublishedPost {
      let post = PublishedPost(platform: .x, accountID: account?.id, accountHandle: "@demo", title: id, caption: "",
                               publishedURL: "https://x.com/demo/status/" + id, remotePostID: id,
                               publishedAt: .now.addingTimeInterval(-daysAgo * 86400))
      context.insert(post)
      return post
    }
    let recent = post(daysAgo: 6.9, id: "1", account: account)
    let old = post(daysAgo: 7.1, id: "2", account: account)
    let browser = post(daysAgo: 30, id: "3", account: nil)
    try context.save()
    precondition(!recent.isTrackingPaused && old.isTrackingPaused)
    precondition(!browser.canPauseTracking && !browser.isTrackingPaused)

    let tracking = PerformanceTrackingService(context: context)
    precondition(account.canAutoRefreshAnalytics)
    for manual in [true, false] {
      recent.nextRefreshAt = nil
      let count = await tracking.refreshDuePosts(posts: [recent, old], accounts: [account], manual: manual)
      precondition(count == 1 && old.snapshots.isEmpty && old.lastRefreshAttemptedAt == nil)
    }
    let skipped = await tracking.refresh(post: old, account: account, manual: true)
    precondition(skipped == nil)

    try tracking.setTrackingPaused(false, for: old)
    let resumed = await tracking.refreshDuePosts(posts: [old], accounts: [account])
    precondition(resumed == 1 && old.snapshots.count == 1 && old.nextRefreshAt != nil)
    try tracking.setTrackingPaused(true, for: recent)
    precondition(recent.isTrackingPaused && recent.nextRefreshAt == nil && recent.snapshots.count == 2)
    try tracking.setTrackingPaused(true, for: browser)
    precondition(browser.trackingPausedByUser == nil)

    let saved = try ModelContext(store).fetch(FetchDescriptor<PublishedPost>())
    precondition(saved.first { $0.id == old.id }?.isTrackingPaused == false)
    precondition(saved.first { $0.id == recent.id }?.isTrackingPaused == true)

    let composition = PlatformComposition(draftID: UUID(), platform: .x, caption: "Older post")
    context.insert(composition)
    let linked = try PublishingService(context: context).attachLivePostURL(
      PublishedLink("https://x.com/demo/status/4", platform: .x)!, for: composition, account: account,
      workflowName: "Browser", workflowVersionNumber: 1, publishedAt: .now.addingTimeInterval(-20 * 86400))
    precondition(!linked.isTrackingPaused, "Linking an older post to an account must track it")
    print("PASS: tracking pauses after 7 days, resumes, and persists the user's choice")
  }

  @MainActor static func verifyCheckoutCallback() async {
    let url = URL(string: "https://checkout.stripe.com/test")!
    for accepted in [true, false] {
      let opened = await openCheckoutURL(url) { requestedURL, completion in
        precondition(requestedURL == url)
        DispatchQueue.global().async {
          dispatchPrecondition(condition: .notOnQueue(.main))
          completion(accepted)
        }
      }
      MainActor.preconditionIsolated()
      precondition(opened == accepted)
    }
    print("PASS: checkout handles browser success and failure from a background queue")
  }

  @MainActor static func main() async throws {
    let tempDir = URL(fileURLWithPath: CommandLine.arguments[1])
    await verifyCheckoutCallback()
    try await verifyTrackingPause(in: tempDir)
    try await verifyTrackingStatus(in: tempDir)
    verifyDefaultAgents()
    try await verifyTrackingAccountChange(in: tempDir)
    try await verifyPublishedLinks(in: tempDir)
    try await LinkedInPublishingTests.run(in: tempDir)
    try await MediumPublishingTests.run(in: tempDir)
    try await verifyEmailStepAndOAuth(in: tempDir)
    try await verifyRewritePresets()
    try await verifyAgentPlatforms(in: tempDir)
    try await verifyCustomPlatforms(in: tempDir)
    try await verifyRewriteWordLimits(in: tempDir)
    try await testStepModels(in: tempDir)
    try await verifyChecks()
    let mediaDir = tempDir.appending(path: "ManagedMedia", directoryHint: .isDirectory)

    verifyIndependentDraftSelections()
    verifyAgentReplyFormatting()
    verifyIntroductions()
    try verifyWorkspaceIsolation(in: tempDir)
    try verifyFlowDuplication(in: tempDir)
    try verifyStepAliases()
    try await verifyAliasReplacement(in: tempDir)
    try await verifyRewriteDestinations(in: tempDir)
    try await PostContentTests.run(in: tempDir)
    await FlowExplainerTests.run()
    try await GenerationNoticeTests.run(in: tempDir)
    try await DraftImprovementTests.run(in: tempDir)
    try DraftSyncTests.run(in: tempDir)
    try DraftFolderTests.run(in: tempDir)
    try verifyPlatformDeletion(in: tempDir)
    try await verifySavedOutputs(in: tempDir)
    try await verifyAddedSteps(in: tempDir)
    try await verifyParallelSteps(in: tempDir)
    try await verifyRunControls(in: tempDir)
    try await verifyAccountRouting(in: tempDir)

    // 1. V1 -> V2 Migration Test using real on-disk legacy store
    let storeURL = tempDir.appending(path: "migration.store")
    do {
      let v1Schema = Schema([RefinementSession.self, RewriteItem.self, TranslationItem.self, ImageItem.self, GenerationCharge.self])
      let v1Container = try ModelContainer(for: v1Schema, configurations: ModelConfiguration(schema: v1Schema, url: storeURL))
      let ctx = v1Container.mainContext
      let legacySession = RefinementSession()
      legacySession.originalText = "Legacy announcement text"
      legacySession.summaryTitle = "Legacy Launch"
      let rw = RewriteItem(presetID: "x", tone: .casual, model: ModelRef(providerID: UUID(), modelID: "gpt-4o"))
      rw.output = "Legacy X output"
      legacySession.rewrites.append(rw)
      let tr = TranslationItem(language: .japanese, model: ModelRef(providerID: UUID(), modelID: "gpt-4o"), sourceRewriteID: nil)
      tr.output = "レガシー翻訳"
      legacySession.translations.append(tr)
      let charge = GenerationCharge(sessionID: legacySession.id, itemID: rw.id, modelID: "gpt-4o", kind: "rewrite")
      charge.costUSD = 0.042
      ctx.insert(legacySession)
      ctx.insert(charge)
      try ctx.save()
    }

    let migrated = StudioPersistence.makeContainer(url: storeURL)
    precondition(migrated.health.isPersistent, "Expected persistent health after V1->V2 migration")
    let context = migrated.container.mainContext
    let survivingSessions = try context.fetch(FetchDescriptor<RefinementSession>())
    let survivingCharges = try context.fetch(FetchDescriptor<GenerationCharge>())
    precondition(survivingSessions.count == 1 && survivingSessions[0].originalText == "Legacy announcement text")
    precondition(survivingSessions[0].rewrites.first?.output == "Legacy X output")
    precondition(survivingSessions[0].translations.first?.output == "レガシー翻訳")
    precondition(survivingCharges.count == 1 && abs((survivingCharges[0].costUSD ?? 0) - 0.042) < 0.0001)
    let migratedDraftCount = try context.fetchCount(FetchDescriptor<ContentDraft>())
    precondition(migratedDraftCount == 0, "Menu bar history must not become studio drafts during migration")

    // 2. Simulated storage failure -> Temporary session blocks external operations while allowing export
    let tempSession = StudioPersistence.makeContainer(simulatePersistentFailure: true)
    precondition(!tempSession.health.isPersistent)
    let tempDraft = ContentDraft(title: "Offline Memo", originalText: "Important draft content.")
    precondition(tempDraft.exportMarkdown().contains("Important draft content."))

    // 3. DAG Circular Connection Detection
    let s1 = WorkflowStepDefinition(kind: .originalText, title: "Original", orderIndex: 0)
    let s2 = WorkflowStepDefinition(kind: .rewrite, title: "Rewrite", orderIndex: 1)
    let cyclicEdges = [
      WorkflowEdge(fromStepID: s1.id, toStepID: s2.id),
      WorkflowEdge(fromStepID: s2.id, toStepID: s1.id),
    ]
    var caughtCycle = false
    do {
      _ = try WorkflowGraphValidator.topologicalOrder(steps: [s1, s2], edges: cyclicEdges)
    } catch WorkflowValidationError.circularConnection {
      caughtCycle = true
    }
    precondition(caughtCycle, "Circular workflow connection must be rejected")

    // 4. Move Shared Translation Below Split (preview delta + affected branches) & Consolidation Check
    let mlSteps = StarterFlows.multilingualLaunchSteps()
    let translateStep = mlSteps.first(where: { $0.kind == .translate && $0.branchPlatform == nil })!
    let preview = WorkflowGraphValidator.previewMoveBelowSplit(stepID: translateStep.id, in: mlSteps, selectedPlatforms: [.x, .linkedin])!
    precondition(preview.beforeRequestCount == 1 && preview.afterRequestCount == 2)
    precondition(preview.affectedBranches.count == 3, "All 3 branches must be marked affected when shared translation moves")
    let moved = WorkflowGraphValidator.applyMoveBelowSplit(stepID: translateStep.id, in: mlSteps, selectedPlatforms: [.x, .linkedin])
    precondition(WorkflowGraphValidator.translationTiming(for: .x, in: moved.updatedSteps) == .translateFirst)
    precondition(WorkflowGraphValidator.translationTiming(for: .youtube, in: moved.updatedSteps) == .none)
    let consolidation = WorkflowGraphValidator.checkConsolidationAboveSplit(kind: .translate, in: moved.updatedSteps)
    precondition(!consolidation.canConsolidate && !consolidation.differences.isEmpty, "Missing YouTube translate must block consolidation with explanation")

    // 5. Temporary branch leaves saved flow unchanged + resume without repeating completed steps + isolated branch invalidation
    StarterFlows.seedIfNeeded(in: context)
    let workflows = try context.fetch(FetchDescriptor<Workflow>())
    let mlWorkflow = workflows.first(where: { $0.name == "Multilingual Launch" })!
    let savedPlatformsBefore = mlWorkflow.targetPlatforms

    let draft = ContentDraft(
      title: "Launch Post",
      originalText: "FineText supports multiple languages. It reduces writing time by 80%.",
      workflowID: mlWorkflow.id,
      enabledPlatforms: [.x, .linkedin]
    )
    draft.temporaryBranches = [TemporaryBranchOverride(platform: .threads, languageCode: "es", customInstructions: "Casual thread")]
    draft.enabledPlatforms = [.x, .linkedin, .threads]
    context.insert(draft)
    try context.save()

    // Both collections share a store, but browsing history must only show menu sessions.
    let drafts = try context.fetch(FetchDescriptor<ContentDraft>())
    let history = try context.fetch(HistoryStore.descriptor(query: "", limit: HistoryStore.pageSize))
    let draftMatches = try HistoryStore.page(in: context, query: draft.originalText, offset: 0)
    precondition(drafts.map(\.id) == [draft.id])
    precondition(history.map(\.id) == [survivingSessions[0].id] && draftMatches.isEmpty)

    let sourceImageFile = tempDir.appending(path: "filmstudio_hero.png")
    try Data("PNG-BYTES".utf8).write(to: sourceImageFile)
    let mockExecutor = MockStepExecutor(sourceFileURL: sourceImageFile)
    let engine = WorkflowExecutionEngine(context: context, executor: mockExecutor, mediaDirectory: mediaDir)

    // Verify temporary storage blocks external steps
    let blockedRun = try engine.createRun(for: draft, workflow: mlWorkflow, baseSteps: mlWorkflow.currentVersion!.steps)
    _ = try await engine.execute(run: blockedRun, originalText: draft.originalText, storageHealth: tempSession.health)
    precondition(blockedRun.status == .failed, "Temporary storage must block external steps")

    // A frozen branch preference seeds its own output, without overwriting a later Composer choice.
    let preferredX = UUID()
    var branchSteps = mlWorkflow.currentVersion!.steps
    let xIndex = branchSteps.firstIndex { $0.branchPlatform == .x && $0.kind == .composePost }!
    branchSteps[xIndex].preferredAccountID = preferredX
    let run = try engine.createRun(for: draft, workflow: mlWorkflow, baseSteps: branchSteps)
    precondition(mlWorkflow.targetPlatforms == savedPlatformsBefore, "Saved workflow must remain unchanged after adding temporary draft branch")

    // Force one branch step to fail once so we can test resume without repeating completed steps
    let linkedinRewrite = run.frozenSteps.first(where: { $0.branchPlatform == .linkedin && $0.kind == .rewrite })!
    await mockExecutor.setFailOnce(linkedinRewrite.id)
    let comps1 = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(run.result(for: linkedinRewrite.id)?.state == .interrupted)
    let executedBeforeResume = await mockExecutor.executedStepIDs.count
    let xOutput = comps1.first { $0.platform == .x }!
    precondition(xOutput.accountID == preferredX)
    precondition(comps1.filter { $0.platform != .x }.allSatisfy { $0.accountID == nil })
    let overrideX = UUID()
    xOutput.accountID = overrideX

    // Verify no auto-publishing happened
    let postsAfterFlow = try context.fetch(FetchDescriptor<PublishedPost>())
    precondition(postsAfterFlow.isEmpty, "Running a flow must never publish automatically")

    // Verify unresolved fact-check warnings carried into compositions ("80%" flagged as needsReview)
    precondition(comps1.allSatisfy { $0.unresolvedClaimCount >= 1 }, "Unresolved claim warnings must propagate into compositions")

    // Verify newly introduced numeric claim detection in rewrites
    let rewriteDrift = ResearchService.detectNewClaimsInRewrite(
      originalText: "FineText helps teams publish faster.",
      rewrittenText: "FineText helps teams publish 95% faster in 2027."
    )
    precondition(!rewriteDrift.isEmpty && rewriteDrift[0].introducedByRewrite)

    // Verify deleting original Film Studio source file leaves FineText's managed copy intact
    let importedAssets = try context.fetch(FetchDescriptor<MediaAsset>())
    precondition(!importedAssets.isEmpty)
    try FileManager.default.removeItem(at: sourceImageFile)
    precondition(importedAssets[0].fileExists(in: mediaDir), "Deleting original Film Studio asset must leave FineText's local copy usable")

    // Resume interrupted run: completed steps (like X rewrite & shared translate) must NOT re-execute!
    let comps2 = try await engine.execute(run: run, originalText: draft.originalText, storageHealth: .persistent)
    precondition(xOutput.accountID == overrideX)
    xOutput.accountID = nil
    let executedAfterResume = await mockExecutor.executedStepIDs.count
    precondition(executedAfterResume - executedBeforeResume == 1, "Resume must only execute the interrupted LinkedIn step, not repeat completed steps")
    precondition(run.result(for: linkedinRewrite.id)?.state == .completed)

    // Verify editing one branch leaves unrelated completed branches unchanged
    let xRewrite = run.frozenSteps.first(where: { $0.branchPlatform == .x && $0.kind == .rewrite })!
    engine.markDownstreamOutdated(in: run, afterChangedStepID: xRewrite.id)
    precondition(run.result(for: linkedinRewrite.id)?.state == .completed, "Editing X branch must leave LinkedIn branch completed")

    // 6. Film Studio cloud resume (no duplicate generate) + sequential local renders
    let videoDraft = ContentDraft(title: "Video", originalText: "Draft", enabledPlatforms: [.youtube])
    context.insert(videoDraft)
    let clip = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .youtube)
    let videoRun = try engine.createRun(for: videoDraft, workflow: nil, baseSteps: [clip])
    await mockExecutor.setOffline(clip.id)
    var failures = 0
    for _ in 0..<2 {
      _ = try await engine.execute(run: videoRun, originalText: "Draft", storageHealth: .persistent) { step, error in
        precondition(step.branchPlatform == .youtube && error.recovery == .connection)
        failures += 1
      }
      precondition(videoRun.result(for: clip.id)?.errorMessage?.contains("Process exited") == true)
    }
    await mockExecutor.setOffline(nil)
    _ = try await engine.execute(run: videoRun, originalText: "Draft", storageHealth: .persistent) { _, _ in
      preconditionFailure("A successful retry must clear the old connection error")
    }
    precondition(failures == 2 && videoRun.result(for: clip.id)?.errorMessage == nil)
    print("PASS: YouTube reports connection failure on initial run and resume, then clears it on recovery")
    let fsTransport = MockFilmStudioTransport(tempDir: tempDir)
    let fsClient = FilmStudioClient(transport: fsTransport, renderQueue: LocalVideoRenderQueue())
    let resumed = try await fsClient.checkAndResumeVideoJob(filmID: "film_cloud_1", itemID: "vid_1", jobID: "job_cloud_99")
    precondition(resumed.status == .completed && resumed.localFileURL != nil)
    let statusCount = await fsTransport.statusCalls
    let resumeCount = await fsTransport.resumeCalls
    precondition(statusCount == 1 && resumeCount == 1, "Existing jobs must resume without starting another generation")

    // 7. All 11 Publishing & Email Connectors + YouTube image-only blocker + Publishing Reliability (success/rejection/ambiguous/auth-expiry)
    let pubService = PublishingService(context: context, registry: .live, mediaDirectory: mediaDir)
    precondition(PublishingPlatform.socialPlatforms.count == 9)
    precondition(PublishingPlatform.emailPlatforms == [.gmail, .outlook])
    precondition(PublishingPlatform.connectedPlatforms.count == 11 && pubService.registry.connector(for: .custom) == nil)
    for platform in PublishingPlatform.connectedPlatforms {
      let connector = pubService.registry.connector(for: platform)
      precondition(connector?.platform == platform)
    }

    do {
      let steps = WorkflowGraphBuilder.addingComposePosts(to: [
        WorkflowStepDefinition(kind: .originalText),
        WorkflowStepDefinition(kind: .rewrite, branchPlatform: .flowcyBlog, presetID: "blog")
      ])
      precondition(steps.contains { $0.kind == .composePost && $0.branchPlatform == .flowcyBlog })
      let account = PublishingAccount(platform: .flowcyBlog, handle: "demo", displayName: "Demo", isSimulated: true)
      let blog = PlatformComposition(draftID: UUID(), platform: .flowcyBlog, title: "A release", caption: "# News")
      blog.accountID = account.id
      context.insert(account)
      context.insert(blog)
      var document = blog.blogDocument
      document.translations.append(BlogTranslation(locale: "zh-HK", title: "更新", markdown: "## 最新消息"))
      try blog.applyBlog(document)
      precondition(blog.blogDocument == document && document.valid)
      precondition(pubService.validate(composition: blog, mediaAssets: [], account: nil).contains { $0.severity == .blocker })
      let imageStep = WorkflowStepDefinition(kind: .generateImage, branchPlatform: .flowcyBlog)
      let videoStep = WorkflowStepDefinition(kind: .generateVideo, branchPlatform: .flowcyBlog)
      let card = WorkflowGraphBuilder.destinations(for: .flowcyBlog, in: steps)[0]
      let plan = PostPlan(platform: .flowcyBlog, destination: card, content: PostContent(), steps: [imageStep, videoStep])
      precondition(plan.automaticMedia.map(\.id) == [imageStep.id, videoStep.id])
      let cover = MediaAsset(kind: .image, title: "Cover", relativeFilePath: "cover.png", mimeType: "image/png", source: .imported)
      let movie = MediaAsset(kind: .video, title: "Clip", relativeFilePath: "clip.mp4", mimeType: "video/mp4", source: .imported)
      let inline = MediaAsset(kind: .image, title: "Inline", relativeFilePath: "inline.png", mimeType: "image/png", source: .imported)
      var withMedia = document
      try await withMedia.attach([cover, movie, inline].map { MediaAssetSnapshot($0, directory: mediaDir) }) { url, _ in
        "/api/v1/blog/media/" + url.lastPathComponent
      }
      precondition(withMedia.cover == "/api/v1/blog/media/cover.png" && withMedia.video == "/api/v1/blog/media/clip.mp4")
      precondition(withMedia.translations.allSatisfy { $0.markdown.hasSuffix("![Image](/api/v1/blog/media/inline.png)") })
      let hash = blog.contentHash
      let result = try await pubService.publish(composition: blog, mediaAssets: [], account: account,
        workflowName: "Blog", workflowVersionNumber: 1, storageHealth: .persistent)
      guard let receipt = result.post else { preconditionFailure("Blog receipt missing") }
      precondition(receipt.publishedURL == "https://flowcy.dev/\(document.translations[0].locale)/blog/\(document.slug)")
      precondition(blog.contentHash == hash && blog.isLockedAfterPublish)
      let metrics = await PerformanceTrackingService(context: context).refresh(post: receipt, account: account, manual: true)
      precondition(metrics?.value(for: .reads) == 1240 && metrics?.value(for: .likes) == 82 &&
        metrics?.value(for: .averageStaySeconds) == 96 && metrics?.value(for: .finishPercent) == 74)
      var update = blog.blogDocument
      update.translations[1].title = "新版本"
      try blog.applyBlog(update)
      precondition(blog.contentHash != hash && !blog.isLockedAfterPublish)
      let updated = try await pubService.publish(composition: blog, mediaAssets: [], account: account,
        workflowName: "Blog", workflowVersionNumber: 1, storageHealth: .persistent)
      precondition(updated.post?.id == receipt.id && receipt.latestSnapshot != nil)
      for attempt in pubService.fetchAttempts(for: blog.id) { context.delete(attempt) }
      context.delete(receipt)
      context.delete(blog)
      context.delete(account)
      try context.save()
      print("PASS: Flowcy Blog workflow, multilingual publish, analytics and update")
    }

    // Short X shares need no account and keep the whole caption in one query value.
    let caption = "C++ & 100% #Swift\n你好 🚀 https://example.com/?a=1&b=2#part"
    let browserPost = PlatformComposition(draftID: draft.id, platform: .x, caption: caption)
    browserPost.hashtags = ["#swift", "#Launch"]
    browserPost.mediaAssetIDs = [importedAssets[0].id]
    let shareURL = XPublishingConnector.shareURL(for: PlatformCompositionSnapshot(browserPost))!
    let parts = URLComponents(url: shareURL, resolvingAgainstBaseURL: false)!
    precondition(parts.scheme == "https" && parts.host == "x.com" && parts.path == "/intent/tweet")
    precondition(parts.fragment == nil && parts.percentEncodedQuery?.contains("+") == false)
    precondition(parts.queryItems == [URLQueryItem(name: "text", value: caption + "\n\n#Launch")])
    precondition(!browserPost.isLockedAfterPublish && pubService.fetchAttempts(for: browserPost.id).isEmpty)
    browserPost.hashtags = []
    browserPost.caption = "  \n"
    precondition(XPublishingConnector.shareURL(for: PlatformCompositionSnapshot(browserPost)) == nil)
    browserPost.caption = String(repeating: "a", count: 281)
    precondition(pubService.validate(composition: browserPost, mediaAssets: [], account: nil).first?.severity == .warning)
    precondition(XPublishingConnector.shareURL(for: PlatformCompositionSnapshot(browserPost)) != nil)

    // One-click browser share plans for Threads, LinkedIn, Facebook, and Instagram (no API required)
    let threadsBrowser = PlatformComposition(draftID: draft.id, platform: .threads, caption: caption)
    threadsBrowser.hashtags = ["#swift", "#Launch"]
    let threadsPlan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(threadsBrowser))!
    let threadsParts = URLComponents(url: threadsPlan.url, resolvingAgainstBaseURL: false)!
    precondition(threadsParts.scheme == "https" && threadsParts.host == "www.threads.net" && threadsParts.path == "/intent/post")
    precondition(threadsParts.percentEncodedQuery?.contains("+") == false)
    precondition(threadsParts.queryItems == [URLQueryItem(name: "text", value: caption + "\n\n#Launch")])
    precondition(threadsPlan.prefillsTextInURL && !threadsPlan.copiesTextToClipboard)
    precondition(pubService.validate(composition: threadsBrowser, mediaAssets: [], account: nil, forBrowserShare: true).isEmpty)

    let linkedInBrowser = PlatformComposition(draftID: draft.id, platform: .linkedin, caption: caption)
    linkedInBrowser.hashtags = ["#Launch"]
    let linkedInPlan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(linkedInBrowser))!
    let linkedInParts = URLComponents(url: linkedInPlan.url, resolvingAgainstBaseURL: false)!
    precondition(linkedInParts.scheme == "https" && linkedInParts.host == "www.linkedin.com" && linkedInParts.path == "/feed/")
    precondition(linkedInParts.percentEncodedQuery?.contains("+") == false)
    precondition(linkedInParts.queryItems == [
      URLQueryItem(name: "shareActive", value: "true"),
      URLQueryItem(name: "text", value: caption + "\n\n#Launch"),
    ])
    precondition(linkedInPlan.prefillsTextInURL && linkedInPlan.copiesTextToClipboard)
    precondition(pubService.validate(composition: linkedInBrowser, mediaAssets: [], account: nil, forBrowserShare: true).isEmpty)

    let fbBrowser = PlatformComposition(draftID: draft.id, platform: .facebook, caption: "Launch day update!")
    let fbPlan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(fbBrowser))!
    precondition(fbPlan.url.absoluteString == "https://www.facebook.com/")
    precondition(!fbPlan.prefillsTextInURL && fbPlan.copiesTextToClipboard && fbPlan.composedText == "Launch day update!")
    precondition(pubService.validate(composition: fbBrowser, mediaAssets: [], account: nil, forBrowserShare: true).isEmpty)

    let igBrowser = PlatformComposition(draftID: draft.id, platform: .instagram, caption: "Behind the scenes")
    let igPlan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(igBrowser))!
    precondition(igPlan.url.absoluteString == "https://www.instagram.com/")
    precondition(!igPlan.prefillsTextInURL && igPlan.copiesTextToClipboard && igPlan.composedText == "Behind the scenes")
    // In browser mode without attached media, Instagram emits an info note rather than blocking sharing.
    let igIssues = pubService.validate(composition: igBrowser, mediaAssets: [], account: nil, forBrowserShare: true)
    precondition(!igIssues.contains(where: { $0.severity == .blocker }))
    precondition(BrowserSharePlan.make(for: PlatformCompositionSnapshot(PlatformComposition(draftID: draft.id, platform: .youtube, caption: "Hi"))) == nil)

    // Web-friendly MediaClipboard verification using an isolated pasteboard
    let testPasteboard = NSPasteboard.withUniqueName()
    defer { testPasteboard.releaseGlobally() }
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let pngBytes = rep.representation(using: .png, properties: [:])!
    let imgFile = mediaDir.appending(path: "clipboard-test.png")
    try pngBytes.write(to: imgFile)
    try verifyDraftImages(pngBytes, file: imgFile, directory: tempDir)
    try await DraftAutosaveTests.run()
    DraftStatisticsTests.run()
    try await DraftBlockTests.run(png: pngBytes, file: imgFile, directory: tempDir)
    let imgAsset = MediaAsset(kind: .image, title: "Test PNG", relativeFilePath: "clipboard-test.png", mimeType: "image/png", source: .imported)
    precondition(MediaClipboard.copyAsset(imgAsset, in: mediaDir, to: testPasteboard))
    precondition(testPasteboard.data(forType: .png) != nil, "Copying an image must supply PNG bytes for web composers")
    precondition(testPasteboard.string(forType: .fileURL) == nil, "Copying an image for web paste must not attach fileURL")

    let vidFile = mediaDir.appending(path: "clipboard-test.mp4")
    try Data("fake-mp4".utf8).write(to: vidFile)
    let vidAsset = MediaAsset(kind: .video, title: "Test Video", relativeFilePath: "clipboard-test.mp4", mimeType: "video/mp4", source: .imported)
    precondition(MediaClipboard.copyAsset(vidAsset, in: mediaDir, to: testPasteboard))
    precondition(testPasteboard.string(forType: .fileURL) != nil, "Copying a video must supply a file URL")
    let exports = tempDir.appending(path: "Desktop", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
    let firstCopy = try ManagedMediaStore.exportCopy(from: vidFile, title: "Launch.mp4", into: exports)
    try Data("new-mp4".utf8).write(to: vidFile)
    let secondCopy = try ManagedMediaStore.exportCopy(from: vidFile, title: "Launch", into: exports)
    precondition(firstCopy.lastPathComponent == "Launch.mp4" && secondCopy.lastPathComponent == "Launch 2.mp4")
    let firstBytes = try Data(contentsOf: firstCopy)
    let secondBytes = try Data(contentsOf: secondCopy)
    precondition(firstBytes == Data("fake-mp4".utf8) && secondBytes == Data("new-mp4".utf8))
    let safeCopy = try ManagedMediaStore.exportCopy(from: vidFile, title: "Clip/Intro", into: exports)
    precondition(safeCopy.lastPathComponent == "Clip-Intro.mp4")
    let existingVTT = exports.appending(path: "Launch 3.vtt")
    try Data("existing".utf8).write(to: existingVTT)
    for ext in CaptionFormat.both.extensions {
      try Data(ext.utf8).write(to: vidAsset.captionURL(in: mediaDir, extension: ext))
    }
    let bundleCopy = try ManagedMediaStore.exportCopy(from: vidFile, title: "Launch", into: exports,
                                                      captions: vidAsset.captionFiles(in: mediaDir))
    precondition(bundleCopy.lastPathComponent == "Launch 4.mp4" && (try? Data(contentsOf: existingVTT)) == Data("existing".utf8))
    precondition(!FileManager.default.fileExists(atPath: exports.appending(path: "Launch 3.mp4").path))
    for ext in CaptionFormat.both.extensions {
      precondition((try? Data(contentsOf: exports.appending(path: "Launch 4." + ext))) == Data(ext.utf8))
    }
    print("PASS: video exports preserve file contents, soft captions, extensions and previous copies")
    print("PASS: Browser share plans (X/Threads/LinkedIn/Facebook/Instagram) and MediaClipboard")

    // YouTube image-only blocker check
    let ytComp = PlatformComposition(draftID: draft.id, platform: .youtube, title: "Launch Video", caption: "Desc")
    ytComp.mediaAssetIDs = [importedAssets[0].id]
    let ytAccount = PublishingAccount(platform: .youtube, handle: "FineText TV", displayName: "FineText TV")
    let ytIssues = pubService.validate(composition: ytComp, mediaAssets: [importedAssets[0]], account: ytAccount)
    precondition(ytIssues.contains(where: { $0.severity == .blocker && $0.code == "video_required" }), "Image-only YouTube composition must show format blocker")

    // Ambiguous network drop disables automatic resubmission
    let xComp = comps1.first(where: { $0.platform == .x })!
    let xAccount = PublishingAccount(platform: .x, handle: "@finetext", displayName: "FineText")
    verifyXCaptionLimits(pubService, account: xAccount)
    precondition(pubService.validate(composition: browserPost, mediaAssets: [], account: xAccount).first?.severity == .blocker)
    precondition(!xAccount.autoRefreshEnabled && xAccount.refreshPolicy == .manual, "Metered X account must default to manual refresh")
    context.insert(xAccount)
    let dropService = PublishingService(
      context: context,
      registry: PublishingConnectorRegistry(connectors: [.x: FailingNetworkConnector(platform: .x, mode: .networkDropAmbiguous)]),
      mediaDirectory: mediaDir
    )
    let (ambiguousAttempt, nilPost) = try await dropService.publish(
      composition: xComp, mediaAssets: [], account: xAccount, workflowName: "ML", workflowVersionNumber: 2, storageHealth: .persistent
    )
    precondition(ambiguousAttempt.state == .needsVerification && nilPost == nil)
    var blockedDuplicate = false
    do {
      _ = try await dropService.publish(composition: xComp, mediaAssets: [], account: xAccount, workflowName: "ML", workflowVersionNumber: 2, storageHealth: .persistent)
    } catch PublishingError.ambiguousAttemptRequiresVerification {
      blockedDuplicate = true
    }
    precondition(blockedDuplicate, "Ambiguous acceptance must block automatic resubmission")

    // Confirmed rejection allows retry
    let liComp = comps2.first(where: { $0.platform == .linkedin })!
    let liAccount = PublishingAccount(platform: .linkedin, handle: "Alex", displayName: "Alex", analyticsPermission: .noAccess)
    context.insert(liAccount)
    let rejectService = PublishingService(
      context: context,
      registry: PublishingConnectorRegistry(connectors: [.linkedin: FailingNetworkConnector(platform: .linkedin, mode: .confirmedRejection)]),
      mediaDirectory: mediaDir
    )
    let (rejectedAttempt, _) = try await rejectService.publish(
      composition: liComp, mediaAssets: [], account: liAccount, workflowName: "ML", workflowVersionNumber: 2, storageHealth: .persistent
    )
    precondition(rejectedAttempt.state == .rejected && rejectedAttempt.state.allowsAutomaticRetry)

    // Authorization expiry preserves composition and blocks retry until reauthorized
    let thComp = comps1.first(where: { $0.platform == .threads })!
    let thAccount = PublishingAccount(platform: .threads, handle: "@finetext", displayName: "FineText")
    context.insert(thAccount)
    let expiryService = PublishingService(
      context: context,
      registry: PublishingConnectorRegistry(connectors: [.threads: FailingNetworkConnector(platform: .threads, mode: .authExpired)]),
      mediaDirectory: mediaDir
    )
    let (expiredAttempt, _) = try await expiryService.publish(
      composition: thComp, mediaAssets: [], account: thAccount, workflowName: "ML", workflowVersionNumber: 2, storageHealth: .persistent
    )
    precondition(expiredAttempt.state == .authorizationExpired && thAccount.publishingPermission == .expired)
    precondition(!thComp.caption.isEmpty, "Auth expiry must preserve approved composition")

    // Manual export does NOT create a PublishedPost
    let exportDir = try pubService.exportForManualPublication(composition: thComp, mediaAssets: [vidAsset], destinationFolder: tempDir)
    precondition(vidAsset.captionFiles(in: exportDir).count == 2)
    precondition(FileManager.default.fileExists(atPath: exportDir.appending(path: "post.txt").path))
    let postsAfterExport = try context.fetch(FetchDescriptor<PublishedPost>())
    precondition(postsAfterExport.isEmpty)

    // 8. Performance Tracking (budget enforcement + timestamped local snapshots) & Agent Insights (exclusions, cloud notice, flow v3 creation)
    let analyticsContainer = StudioPersistence.makeContainer(url: tempDir.appending(path: "analytics.store")).container
    let analyticsCtx = analyticsContainer.mainContext
    StarterFlows.seedIfNeeded(in: analyticsCtx)
    PerformanceTrackingService.seedDemoDataIfNeeded(in: analyticsCtx)
    let analyticsWorkflows = try analyticsCtx.fetch(FetchDescriptor<Workflow>())
    let analyticsML = analyticsWorkflows.first(where: { $0.name == "Multilingual Launch" })!
    let allPosts = try analyticsCtx.fetch(FetchDescriptor<PublishedPost>())
    let allAccounts = try analyticsCtx.fetch(FetchDescriptor<PublishingAccount>())
    let perfService = PerformanceTrackingService(context: analyticsCtx)
    // Refresh a measured post so the two gap-only fixtures stay excluded regardless of fetch order.
    let firstXPost = allPosts.first { $0.platform == .x && $0.title == "FineText launch" }!
    let firstXAcct = allAccounts.first(where: { $0.id == firstXPost.accountID })!
    let beforeSnapCount = firstXPost.snapshots.count
    _ = await perfService.refresh(post: firstXPost, account: firstXAcct, manual: true)
    precondition(firstXPost.snapshots.count == beforeSnapCount + 1, "Refresh must append a new timestamped snapshot")
    precondition(firstXPost.latestSnapshot?.formattedValue(for: .saves) == "—", "Unavailable metric must format as em-dash")
    precondition(firstXPost.latestSnapshot?.formattedValue(for: .quotes) == "0", "Measured zero must format as 0")

    // Budget limit stops automatic refresh
    firstXAcct.monthlyRequestBudget = firstXAcct.monthlyRequestsUsed
    precondition(!firstXAcct.canAutoRefreshAnalytics, "Exhausted metered budget must stop automatic refreshes")

    try verifyInsightDashboard(posts: allPosts)
    try await verifyPostReports(posts: allPosts, in: analyticsCtx)

    // Post comparisons and flow revision preserving v2
    let insightsService = InsightsAgentService(context: analyticsCtx)
    let conversationID = UUID()

    let report = await insightsService.analyze(
      question: "Do shorter openings get more replies on X?",
      posts: allPosts,
      workflows: analyticsWorkflows,
      platformFilter: .x,
      daysWindow: 30,
      modelMode: .local, conversationID: conversationID
    )
    precondition(report.conversationID == conversationID)
    precondition(report.comparablePostCount == 12, "Expected 12 comparable X posts, got \(report.comparablePostCount)")
    precondition(report.excludedPostCount == 2, "Expected 2 excluded gap posts, got \(report.excludedPostCount)")
    precondition(!report.caveatText.isEmpty && report.hasSuggestedRevision)

    let draftScope = UUID()
    firstXPost.draftID = draftScope
    let scopedReport = await insightsService.analyze(
      question: report.question, posts: allPosts, workflows: analyticsWorkflows,
      draftID: draftScope, platformFilter: .x, conversationID: UUID()
    )
    precondition(report.draftID == nil && scopedReport.draftID == draftScope)
    precondition(scopedReport.supportingPostIDs == [firstXPost.id] && scopedReport.excludedPostIDs.isEmpty)
    let emptyReport = await insightsService.analyze(
      question: report.question, posts: allPosts, workflows: analyticsWorkflows,
      draftID: UUID(), conversationID: UUID()
    )
    precondition(emptyReport.comparablePostCount == 0 && emptyReport.excludedPostCount == 0)

    let vBefore = analyticsML.currentVersionNumber
    let vCountBefore = analyticsML.versions.count
    let createdVersion = insightsService.applySuggestedRevision(report: report, to: analyticsML)
    precondition(createdVersion != nil && analyticsML.currentVersionNumber == vBefore + 1)
    precondition(analyticsML.versions.count == vCountBefore + 1, "Accepting insight revision must preserve earlier flow versions")

    // 9. Agent Chat JSON UI spec validation, formatting, and launch isolation
    precondition(FineTextSession(arguments: ["FineText", "-FineTextAgentPreview"]) == .demo, "Agent preview must run in isolated demo session")

    let validUIJSON = """
    {
      "root": "root",
      "elements": {
        "root": { "type": "Stack", "props": { "direction": "vertical", "gap": "medium" }, "children": ["stat1", "link1", "btn1"] },
        "stat1": { "type": "Stat", "props": { "label": "Engagement", "value": 0.42, "format": "percent", "tone": "positive" } },
        "link1": { "type": "Link", "props": { "title": "FineText", "url": "https://finetext.app" } },
        "btn1": { "type": "Button", "props": { "label": "Open Sheet", "action": { "type": "present", "target": "sheet1" } } },
        "sheet1": { "type": "Sheet", "props": { "title": "Details" }, "children": ["txt1"] },
        "txt1": { "type": "Text", "props": { "text": "Detached sheet content" } }
      }
    }
    """
    let parsedSpec = try JSONDecoder().decode(AgentUISpec.self, from: Data(validUIJSON.utf8))
    try parsedSpec.validate()
    precondition(parsedSpec.descendantIDs(from: "root") == ["root", "stat1", "link1", "btn1"])
    precondition(AgentUIFormatter.format(.number(0.42), format: "percent") == "42%")
    precondition(AgentUIFormatter.format(.number(125), format: "duration") == "2m 5s")

    // Reject unknown element types
    let badTypeJSON = #"{"root":"r","elements":{"r":{"type":"EvilWidget"}}}"#
    do {
      _ = try JSONDecoder().decode(AgentUISpec.self, from: Data(badTypeJSON.utf8))
      preconditionFailure("Unknown element type must be rejected")
    } catch {}

    // Reject cycles / duplicate references
    let cycleSpec = AgentUISpec(
      root: "a",
      elements: [
        "a": AgentUIElement(type: .stack, children: ["b"]),
        "b": AgentUIElement(type: .stack, children: ["a"]),
      ]
    )
    do {
      try cycleSpec.validate()
      preconditionFailure("Cyclic UI tree must be rejected")
    } catch let error as AgentUISpecError {
      precondition(error == .duplicateOrCyclicChild("a"))
    }

    // Reject non-http(s) links and non-https images
    let badLinkSpec = AgentUISpec(
      root: "l",
      elements: ["l": AgentUIElement(type: .link, props: ["title": .string("Bad"), "url": .string("javascript:alert(1)")])]
    )
    do {
      try badLinkSpec.validate()
      preconditionFailure("Unsafe link scheme must be rejected")
    } catch is AgentUISpecError {}

    // 10. Rich Markdown codec (Notion-style hidden syntax) & platform-aware rewrite formatting policy
    let richMarkdown = """
    # Launch Plan

    Today we're introducing **FineText Flows** with *seamless* ~~legacy~~ `v2` publishing and [docs](https://finetext.app).

    - Write once with <u>rich</u> formatting and #FineText tags
    - Keep `snake_case_name` identifiers intact

    1. First check claims
    2. Then adapt per platform

    > Built for teams shipping across channels.
    """
    let attributed = DraftMarkdown.attributedString(fromMarkdown: richMarkdown)
    // Raw Markdown syntax must never be shown in the rendered rich text buffer.
    precondition(!attributed.string.contains("**"), "Bold markers must not be visible in rich text")
    precondition(!attributed.string.contains("~~"), "Strikethrough markers must not be visible in rich text")
    precondition(!attributed.string.contains("`"), "Inline code backticks must not be visible in rich text")
    precondition(!attributed.string.contains("# Launch"), "Heading prefix must not be visible in rich text")
    precondition(!attributed.string.contains("[docs]("), "Link syntax must not be visible in rich text")
    precondition(!attributed.string.contains("<u>"), "Underline tag must not be visible in rich text")
    precondition(attributed.string.contains("#FineText"), "Hashtags must stay intact")
    precondition(attributed.string.contains("snake_case_name"), "Underscored identifiers must stay intact")
    // Verify semantic attributes were applied properly.
    precondition(DraftMarkdown.blockStyle(in: attributed.attributes(at: 0, effectiveRange: nil)) == .heading1)

    // Bidirectional round-trip: NSAttributedString -> canonical Markdown -> plain text.
    let roundTripped = DraftMarkdown.markdown(from: attributed)
    precondition(roundTripped.contains("# Launch Plan"), "Heading must serialize back to Markdown: \(roundTripped)")
    precondition(roundTripped.contains("**FineText Flows**"), "Bold must serialize back to Markdown: \(roundTripped)")
    precondition(roundTripped.contains("*seamless*"), "Italic must serialize back to Markdown: \(roundTripped)")
    precondition(roundTripped.contains("~~legacy~~"), "Strikethrough must serialize back to Markdown: \(roundTripped)")
    precondition(roundTripped.contains("`v2`"), "Inline code must serialize back to Markdown: \(roundTripped)")
    precondition(roundTripped.contains("[docs](https://finetext.app)"), "Link must serialize back to Markdown: \(roundTripped)")
    precondition(roundTripped.contains("<u>rich</u>"), "Underline must serialize back to Markdown: \(roundTripped)")
    precondition(roundTripped.contains("- Write once"), "Bullet list must serialize back to Markdown: \(roundTripped)")
    precondition(roundTripped.contains("1. First check claims"), "Numbered list must serialize back to Markdown: \(roundTripped)")
    precondition(roundTripped.contains("2. Then adapt per platform"), "Numbered list must increment: \(roundTripped)")
    precondition(roundTripped.contains("> Built for teams"), "Blockquote must serialize back to Markdown: \(roundTripped)")

    // Plain-text conversion for plain-text platforms must remove Markdown syntax while keeping hashtags & URLs.
    let plain = DraftMarkdown.plainText(fromMarkdown: richMarkdown)
    precondition(plain.hasPrefix("Launch Plan\n"), "Plain text heading should drop '# '")
    precondition(!plain.contains("**") && !plain.contains("~~") && !plain.contains("`") && !plain.contains("<u>"))
    precondition(plain.contains("docs (https://finetext.app)"), "Links should degrade cleanly to readable URLs: \(plain)")
    precondition(plain.contains("• Write once with rich formatting and #FineText tags"), "Bullets and hashtags should be preserved: \(plain)")
    precondition(plain.contains("1. First check claims") && plain.contains("2. Then adapt per platform"))

    // ContentDraft displayTitle strips Markdown heading syntax when title is empty.
    let untitledMarkdownDraft = ContentDraft(title: "", originalText: "## **Launch** Update\nBody text")
    precondition(untitledMarkdownDraft.displayTitle == "Launch Update", "displayTitle should strip Markdown: \(untitledMarkdownDraft.displayTitle)")

    // Platform formatting policy decisions.
    precondition(PlatformFormattingPolicy.preferredFormat(for: .x) == .plainText)
    precondition(PlatformFormattingPolicy.preferredFormat(for: .linkedin) == .plainText)
    precondition(PlatformFormattingPolicy.preferredFormat(for: .threads) == .plainText)
    precondition(PlatformFormattingPolicy.preferredFormat(for: .instagram) == .plainText)
    precondition(PlatformFormattingPolicy.preferredFormat(for: .youtube) == .plainText)
    precondition(PlatformFormattingPolicy.preferredFormat(for: .tiktok) == .plainText)
    precondition(PlatformFormattingPolicy.preferredFormat(for: .gmail) == .plainText)
    precondition(PlatformFormattingPolicy.preferredFormat(for: nil, presetID: "blog") == .markdown)
    precondition(PlatformFormattingPolicy.preferredFormat(for: nil, presetID: "reddit") == .markdown)
    precondition(PlatformFormattingPolicy.preferredFormat(for: nil, presetID: "x") == .plainText)
    precondition(PlatformFormattingPolicy.preferredFormat(for: nil, presetID: "message") == .plainText)
    precondition(PlatformFormattingPolicy.preferredFormat(for: nil, presetID: nil) == .markdown, "Shared pre-split steps keep Markdown")
    precondition(PlatformFormattingPolicy.preferredFormat(for: .x, override: .markdown) == .markdown, "Explicit override must be respected")

    // LiveWorkflowStepExecutor prompt & output enforcement: X gets plain text, Blog/shared keeps Markdown.
    let capturedPrompts = Mutex([String]())
    let formattingExecutor = LiveWorkflowStepExecutor(
      textGenerator: { prompt, _ in
        capturedPrompts.withLock { $0.append(prompt) }
        // Simulate a model that accidentally includes Markdown in its reply.
        return ("# Announcement\n\nCheck **FineText** at [site](https://finetext.app) #FineText", "mock", 0.0)
      },
      imageGenerator: { _, _, _ in nil }
    )
    let xRewriteStep = WorkflowStepDefinition(kind: .rewrite, title: "Rewrite", branchPlatform: .x, presetID: "x")
    let xRewriteOutput = try await formattingExecutor.execute(
      StepExecutionInput(
        runID: UUID(), draftID: UUID(), originalText: richMarkdown, upstreamText: richMarkdown,
        step: xRewriteStep, upstreamReferences: [], upstreamMediaIDs: [],
        existingFilmID: nil, existingItemID: nil, existingJobID: nil
      )
    )
    precondition(!xRewriteOutput.text.contains("**") && !xRewriteOutput.text.contains("# Announcement"), "X rewrite must strip Markdown syntax: \(xRewriteOutput.text)")
    precondition(xRewriteOutput.text.contains("site (https://finetext.app)") && xRewriteOutput.text.contains("#FineText"), "X rewrite must preserve URLs and hashtags: \(xRewriteOutput.text)")

    let blogRewriteStep = WorkflowStepDefinition(kind: .rewrite, title: "Rewrite", branchPlatform: nil, presetID: "blog")
    let blogOutput = try await formattingExecutor.execute(
      StepExecutionInput(
        runID: UUID(), draftID: UUID(), originalText: richMarkdown, upstreamText: richMarkdown,
        step: blogRewriteStep, upstreamReferences: [], upstreamMediaIDs: [],
        existingFilmID: nil, existingItemID: nil, existingJobID: nil
      )
    )
    precondition(blogOutput.text.contains("# Announcement") && blogOutput.text.contains("**FineText**"), "Blog rewrite must keep Markdown syntax: \(blogOutput.text)")

    let promptsSeen = capturedPrompts.withLock { $0 }
    precondition(promptsSeen.count == 2)
    precondition(promptsSeen[0].contains("only supports plain text"), "X prompt must instruct plain text")
    precondition(promptsSeen[1].contains("supports Markdown"), "Blog prompt must instruct Markdown")

    print("PASS: V1->V2 migration, temporary-session gating, DAG cycle rejection, split moves, resume without repeats, branch isolation, Film Studio cloud resume & sequential local queue, managed media copy survival, 7 connectors & publishing reliability, metered analytics snapshots, evidence-based insights + flow versioning, Agent JSON UI spec validation, and rich Markdown draft + platform formatting policy!")
  }
}

private func testFilmUninstallGuards(in directory: URL) async throws {
  let manager = FileManager.default
  let root = directory.appending(path: "uninstall")
  let cli = FilmStudioCLI(bundle: root.appending(path: "FilmStudioCore.app"))
  try manager.createDirectory(at: cli.executable.deletingLastPathComponent(), withIntermediateDirectories: true)
  try manager.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: cli.executable)
  let lock = root.appending(path: "com.rxlab.film-workflow/filmstudio-update.lock")
  try manager.createDirectory(at: lock.deletingLastPathComponent(), withIntermediateDirectories: true)
  let fd = Darwin.open(lock.path, O_CREAT | O_RDWR, 0o600)
  precondition(fd >= 0 && flock(fd, LOCK_SH | LOCK_NB) == 0)
  do {
    try await cli.uninstall(support: root) { _ in preconditionFailure("An active session must block removal") }
    preconditionFailure("Expected a busy CLI")
  } catch FilmStudioError.toolError(let message) { precondition(message.contains("in use")) }
  Darwin.close(fd)
  do {
    try await cli.uninstall(support: root) { _ in preconditionFailure("Never trash an unverified app") }
    preconditionFailure("Expected signature verification to fail")
  } catch FilmStudioError.cliUnavailable {}
  precondition(cli.installed)
  print("PASS: Film Studio CLI uninstall protects active sessions and unverified bundles")
}

private func testFilmCLI(in directory: URL) async throws {
  try await testFilmUninstallGuards(in: directory)
  guard let folder = ProcessInfo.processInfo.environment["FINETEXT_CLI_FIXTURE"] else { return }
  let releases = URL(fileURLWithPath: folder, isDirectory: true)
  let release = try JSONDecoder().decode(FilmStudioCLI.Release.self,
    from: Data(contentsOf: releases.appending(path: "filmstudio-core.json")))
  let launcher = directory.appending(path: "filmstudio-core")
  let cli = FilmStudioCLI(bundle: directory.appending(path: "FilmStudioCore.app"), launcher: launcher)
  let archive = releases.appending(path: "filmstudio-core-macos-arm64.zip")
  do {
    _ = try await cli.install(archive: archive, release: .init(version: release.version, signature: Data()))
    preconditionFailure("An invalid release signature must never install")
  } catch FilmStudioError.toolError {}
  precondition(!cli.installed)
  let version = try await cli.install(archive: archive, release: release)
  precondition(version == release.version)
  do {
    _ = try await cli.install(archive: archive, release: release)
    preconditionFailure("A second install must not overwrite the existing CLI")
  } catch FilmStudioError.toolError {}
  let transport = LiveFilmStudioTransport(cli: cli, directory: directory)
  let client = FilmStudioClient(transport: transport)
  try await client.checkConnection()
  let step = WorkflowStepDefinition(kind: .generateVideo, instructions: "Fade in", durationSeconds: 1, aspectRatio: "16:9")
  let composition = try FilmStudioComposition(step: step, text: "FineText")
  let video = try await client.stage(composition, filmID: nil)
  let saved = try await client.composition(video)
  precondition(saved.source == (try? composition.source()))
  try await client.checkComposition(video)
  let output = try await client.render(composition, video: video, audio: [])
  precondition(output.localFileURL?.pathExtension == "mp4" && output.durationSeconds != nil)
  print("PASS: signed standalone CLI installation, project creation, editing, frames and MP4 export")
  if let endpoint = ProcessInfo.processInfo.environment["FINETEXT_CLI_LOOPBACK"],
     let url = URL(string: endpoint), url.host == "127.0.0.1" {
    let offline = LiveFilmStudioTransport(cli: cli, directory: directory,
                                         flowcyBaseURL: "http://127.0.0.1:0", token: { "fixture" })
    do {
      _ = try await FilmStudioClient(transport: offline).generateMusic(
        filmID: video.filmID, prompt: "Piano", durationSeconds: 30)
      preconditionFailure("An unreachable Flowcy server must fail the music step")
    } catch FilmStudioError.toolError(let message) {
      precondition(message.contains("generate music") && message.contains(offline.flowcyBaseURL), message)
    }
    print("PASS: offline soundtrack error identifies the operation and local Flowcy server")
    let service = LiveFilmStudioTransport(cli: cli, directory: directory, flowcyBaseURL: endpoint, token: { "fixture" })
    let cloud = FilmStudioClient(transport: service)
    let models = try await cloud.videoModels()
    precondition(models.first?.creditsPerUnit == 2 && models.first?.id == "video-fixture")
    let id = video.filmID
    let still = try await cloud.generateImage(filmID: id, prompt: "Sunset", aspectRatio: "16:9")
    let voice = try await cloud.generateNarration(filmID: id, script: "Welcome", instructions: "Upbeat", provider: .azure)
    let musicModels = try await cloud.models(for: .music)
    precondition(musicModels.first?.id == "music-fixture")
    let music = try await cloud.generateMusic(filmID: id, prompt: "Piano", durationSeconds: 30, modelID: musicModels[0].id)
    let score = FilmStudioClip(kind: .music, filmID: id, sourceID: music.sourceID!,
                               duration: music.durationSeconds, loops: true)
    let scoredVideo = try await cloud.render(composition, video: video, audio: [score])
    let asset = AVURLAsset(url: scoredVideo.localFileURL!)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    let videoTracks = try await asset.loadTracks(withMediaType: .video)
    precondition(!audioTracks.isEmpty && !videoTracks.isEmpty)
    print("PASS: Film Studio exported video with a Flowcy soundtrack")
    let checkpoint = Mutex<String?>(nil)
    let take: FilmStudioMediaResponse
    do {
      take = try await cloud.generateModelVideo(filmID: id, model: models[0], prompt: "Pan",
        aspect: "16:9", seconds: 8) { film, item, model in
          precondition(film == id && model == "video-fixture")
          checkpoint.withLock { $0 = item }
        }
    } catch FilmStudioError.authenticationRequired {
      guard let item = checkpoint.withLock({ $0 }) else { preconditionFailure("Missing video checkpoint") }
      take = try await cloud.checkAndResumeVideoJob(filmID: id, itemID: item, jobID: item)
      precondition(take.itemID == item && take.status == .completed)
      print("PASS: CLI resumed an accepted job after interrupted polling")
    }
    let recovered = try await cloud.checkAndResumeVideoJob(filmID: id, itemID: take.itemID, jobID: take.itemID)
    precondition(recovered.localFileURL == take.localFileURL && recovered.sourceID == take.sourceID)
    precondition([still, voice, music, take].allSatisfy { $0.localFileURL != nil && $0.filmID == id })
    print("PASS: CLI model catalog, image, narration, music, video and recovery with loopback Flowcy")
  }
  let manager = FileManager.default
  let trash = directory.appending(path: "Trash")
  try manager.createDirectory(at: trash, withIntermediateDirectories: true)
  let moveToTrash: @Sendable (URL) throws -> Void = { url in
    try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
  }
  try manager.createSymbolicLink(at: launcher, withDestinationURL: cli.executable)
  try await cli.uninstall(support: directory, moveToTrash: moveToTrash)
  precondition(!cli.installed && !transport.isInstalled())
  precondition((try? manager.destinationOfSymbolicLink(atPath: launcher.path)) == nil)
  precondition(manager.fileExists(atPath: output.localFileURL!.path))
  _ = try await cli.install(archive: archive, release: release)
  try manager.createSymbolicLink(atPath: launcher.path, withDestinationPath: "/usr/bin/true")
  try manager.removeItem(at: trash.appending(path: cli.bundle.lastPathComponent))
  try await cli.uninstall(support: directory, moveToTrash: moveToTrash)
  precondition((try? manager.destinationOfSymbolicLink(atPath: launcher.path)) == "/usr/bin/true")
  print("PASS: CLI removal, reinstall, media preservation and launcher ownership")
}

extension PlatformComposition {
  /// The rewrite on the card this post came from.
  func rewrite(in steps: [WorkflowStepDefinition]) -> WorkflowStepDefinition? {
    WorkflowGraphBuilder.source(of: rewriteStepID, for: platform, in: steps)?.rewrite
  }
}
