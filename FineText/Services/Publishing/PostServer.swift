import Foundation

/// Authenticated FineText service for account connections, publishing and tracking.
enum PostServer {
  #if DEBUG
  static let endpoint = URL(string: "http://localhost:3000/api/posts")!
  #else
  static let endpoint = URL(string: "https://finetext.app/api/posts")!
  #endif

  struct Failure: LocalizedError, Sendable {
    let status: Int
    let message: String
    var errorDescription: String? { message }
  }

  struct Observation: Decodable, Sendable {
    let observationID: UUID?
    let capturedAt: Double
    let manualEntryID: UUID?
    let source: String?
    let metrics: [String: Int]
    var values: [MetricKey: Int?] {
      var result: [MetricKey: Int?] = [:]
      for (key, value) in metrics {
        if let metric = MetricKey(rawValue: key) { result[metric] = value }
      }
      return result
    }

    init(
      observationID: UUID? = nil,
      capturedAt: Double,
      manualEntryID: UUID? = nil,
      source: String? = nil,
      metrics: [String: Int]
    ) {
      self.observationID = observationID
      self.capturedAt = capturedAt
      self.manualEntryID = manualEntryID
      self.source = source
      self.metrics = metrics
    }
  }

  struct MediumTrackingCapabilities: Decodable, Sendable {
    struct RestorableReceipt: Decodable, Sendable {
      let publicationKey: String
      let accountID: String
      let remoteID: String
      let publishStatus: String
    }

    let available: Bool
    let pricePerRefresh: Int
    let supportedMetrics: [String]
    let eligible: Bool
    let reason: String?
    let restorableReceipt: RestorableReceipt?
  }

  struct History: Decodable, Sendable {
    let snapshots: [Observation]?
    let remaining: Int
    let expiresAt: Double?
    /// When the server refreshes the post next. Nil without a schedule.
    let nextRefreshAt: Double?
  }

  struct Pack: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let amount: Int
    let currency: String
    let priceAmountCents: Int
  }

  struct Wallet: Decodable, Sendable {
    let balance: Int
    let prices: [String: Int]
    let topups: [Pack]
  }

  static func request<T: Decodable & Sendable>(_ body: [String: Any]) async throws -> T {
    #if canImport(RxAuthSwift)
    guard FineTextSession.current == .normal else { throw Failure(status: 400, message: "Demo session") }
    let encoded = try JSONSerialization.data(withJSONObject: body)
    for retry in [false, true] {
      let bearer: String
      do { bearer = try await FlowcyAccount.shared.accessToken(forceRefresh: retry) }
      catch { throw Failure(status: 401, message: "Sign in to Flowcy first.") }
      var request = URLRequest(url: endpoint, timeoutInterval: 310)
      request.httpMethod = "POST"
      request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = encoded
      let (data, response) = try await URLSession.shared.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      if status == 401 && !retry { continue }
      guard status == 200 else {
        let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
        throw Failure(status: status, message: message ?? "FineText server unavailable.")
      }
      return try JSONDecoder().decode(T.self, from: data)
    }
    #endif
    throw Failure(status: 401, message: "Sign in to Flowcy first.")
  }

  static func prices() async throws -> [String: Int] { try await request(["action": "prices"]) }

  static func mediumCapabilities(
    postID: UUID? = nil,
    publicationKey: String? = nil,
    accountID: String? = nil,
    remoteID: String? = nil
  ) async throws -> MediumTrackingCapabilities {
    var body: [String: Any] = ["action": "trackingCapabilities", "platform": "medium"]
    if let postID { body["postID"] = postID.uuidString }
    if let publicationKey, !publicationKey.trimmed.isEmpty { body["publicationKey"] = publicationKey }
    if let accountID, !accountID.trimmed.isEmpty { body["accountID"] = accountID }
    if let remoteID, !remoteID.trimmed.isEmpty { body["remoteID"] = remoteID }
    return try await request(body)
  }

  static func record(postID: UUID, platform: PublishingPlatform, value: Int, key: UUID) async throws -> Observation {
    try await request(["action": "record", "postID": postID.uuidString, "platform": platform.rawValue,
                       "key": key.uuidString, "value": value])
  }

  static func recordMetrics(postID: UUID, platform: PublishingPlatform, metrics: [MetricKey: Int], key: UUID) async throws -> Observation {
    let raw = Dictionary(uniqueKeysWithValues: metrics.map { ($0.key.rawValue, $0.value) })
    return try await request(["action": "record", "postID": postID.uuidString, "platform": platform.rawValue,
                              "key": key.uuidString, "metrics": raw])
  }

  static func correctCount(postID: UUID, platform: PublishingPlatform, entryID: UUID?, capturedAt: Date,
                           previous: Int, value: Int) async throws -> Observation {
    var body: [String: Any] = ["action": "correctCount", "postID": postID.uuidString, "platform": platform.rawValue,
                               "capturedAtMS": Int((capturedAt.timeIntervalSince1970 * 1000).rounded()),
                               "previous": previous, "value": value]
    body["key"] = entryID?.uuidString
    return try await request(body)
  }

  static func correctMetrics(postID: UUID, platform: PublishingPlatform, entryID: UUID?, capturedAt: Date,
                             previous: [MetricKey: Int], metrics: [MetricKey: Int]) async throws -> Observation {
    let prevRaw = Dictionary(uniqueKeysWithValues: previous.map { ($0.key.rawValue, $0.value) })
    let nextRaw = Dictionary(uniqueKeysWithValues: metrics.map { ($0.key.rawValue, $0.value) })
    var body: [String: Any] = ["action": "correctCount", "postID": postID.uuidString, "platform": platform.rawValue,
                               "capturedAtMS": Int((capturedAt.timeIntervalSince1970 * 1000).rounded()),
                               "previous": prevRaw, "metrics": nextRaw]
    body["key"] = entryID?.uuidString
    return try await request(body)
  }

  static func wallet() async throws -> Wallet { try await request(["action": "wallet"]) }

  static func checkout(_ id: String) async throws -> URL {
    struct Checkout: Decodable { let url: URL }
    let result: Checkout = try await request(["action": "checkout", "topupId": id])
    guard result.url.scheme == "https", result.url.host == "checkout.stripe.com" else {
      throw Failure(status: 400, message: "Invalid checkout URL.")
    }
    return result.url
  }

  static func tracking(_ action: String, postID: UUID) async throws -> History {
    try await request(["action": action, "postID": postID.uuidString])
  }

  static func identity(_ account: PublishingAccountSnapshot) throws -> [String: String] {
    guard !account.isSimulated else { throw Failure(status: 400, message: "Demo account") }
    return ["platform": account.platform.rawValue, "accountID": account.remoteAccountID]
  }

  static func observe<T: Decodable & Sendable>(
    postID: UUID, remoteID: String, publishedAt: Date, account: PublishingAccountSnapshot,
    schedule: Int? = nil, sixHourly: Bool = false, expectedPrice: Int? = nil, deadline: Date? = nil,
    publicationKey: String? = nil, consent: Bool = false
  ) async throws -> T {
    var body: [String: Any] = try identity(account)
    body["postID"] = postID.uuidString
    body["remoteID"] = remoteID
    body["publishedAt"] = publishedAt.timeIntervalSince1970
    if let publicationKey { body["publicationKey"] = publicationKey }
    if consent { body["consent"] = true }
    if let schedule, let expectedPrice {
      body["expectedPrice"] = expectedPrice
      body["action"] = "schedule"
      body["maxRefreshes"] = schedule
      body["sixHourly"] = sixHourly
      body["expiresAt"] = deadline.map { $0.timeIntervalSince1970 as Any } ?? NSNull()
    } else {
      body["action"] = "analytics"
      body["key"] = UUID().uuidString
      if let expectedPrice { body["expectedPrice"] = expectedPrice }
    }
    return try await request(body)
  }

  static func verify(_ key: String, remoteID: String?, account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    var body = try identity(account)
    body["action"] = "status"
    body["remoteID"] = remoteID ?? ""
    body["key"] = key
    return try await request(body)
  }

  static func orderedMedia(_ selected: [UUID], from assets: [MediaAssetSnapshot]) throws -> [MediaAssetSnapshot] {
    guard selected.count == assets.count, Set(selected).count == selected.count,
          Set(selected) == Set(assets.map(\.id)) else {
      throw Failure(status: 400, message: "Reselect missing attachments before publishing.")
    }
    return selected.compactMap { id in assets.first { $0.id == id } }
  }

  private static func stage(_ asset: MediaAssetSnapshot) async throws -> [String: Any] {
    struct Ticket: Decodable { let url: URL; let id: String }
    let values = try asset.localFileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard values.isRegularFile == true, let size = values.fileSize, size > 0,
          asset.kind == .image || asset.kind.isVideoCompatible else {
      throw Failure(status: 400, message: "Select an image or video to upload.")
    }
    var file: [String: Any] = ["mime": asset.mimeType, "size": size]
    let ticket: Ticket = try await request(["action": "upload", "file": file])
    guard ticket.url.scheme == "https" else { throw URLError(.badURL) }
    var upload = URLRequest(url: ticket.url, timeoutInterval: 900)
    upload.httpMethod = "PUT"
    upload.setValue(asset.mimeType, forHTTPHeaderField: "Content-Type")
    upload.setValue("*", forHTTPHeaderField: "If-None-Match")
    let (_, response) = try await URLSession.shared.upload(for: upload, fromFile: asset.localFileURL)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.cannotCreateFile) }
    file["id"] = ticket.id
    return file
  }

  static func publish(_ composition: PlatformCompositionSnapshot, mediaAssets: [MediaAssetSnapshot],
                      account: PublishingAccountSnapshot, key: String) async throws -> PublishOutcome {
    var submitted = false
    do {
      var body: [String: Any] = try identity(account)
      var media: [[String: Any]] = []
      for asset in try orderedMedia(composition.mediaAssetIDs, from: mediaAssets) {
        media.append(try await stage(asset))
      }
      body["action"] = "publish"
      body["key"] = key
      body["media"] = media
      body["title"] = composition.title
      body["caption"] = (composition.platform == .youtube || composition.platform == .medium) ? composition.caption :
        BrowserSharePlan.composedText(for: composition, characterLimit: composition.captionLimit)
      body["hashtags"] = composition.hashtags
      body["description"] = composition.descriptionText
      body["visibility"] = composition.visibility.rawValue
      submitted = true
      return try await request(body)
    } catch {
      let status = (error as? Failure)?.status
      if submitted && ![400, 401, 402, 403, 404, 422].contains(status ?? 0) { throw error }
      let state: PublicationState = status == 403 || error is SocialOAuthError ? .authorizationExpired : .rejected
      return PublishOutcome(state: state, remotePostID: nil, remotePostURL: nil, errorMessage: error.localizedDescription)
    }
  }
}
