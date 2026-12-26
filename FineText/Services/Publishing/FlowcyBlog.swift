import Foundation
import UniformTypeIdentifiers

struct BlogTitle: Decodable, Sendable {
  let locale: String
  let title: String
}

struct BlogSummary: Decodable, Identifiable, Sendable {
  let id: UUID
  let slug: String
  let titles: [BlogTitle]
  let publishedAt: String?
  let reads: Int
  let likes: Int
  let averageSeconds: Double
  let finishRate: Double

  var url: URL {
    FlowcyEndpoint.mediaBaseURL.appending(path: "\(titles.first?.locale ?? "en")/blog/\(slug)")
  }
}

struct BlogPage: Decodable, Sendable {
  let posts: [BlogSummary]
  let nextOffset: Int?
}

struct BlogTranslation: Codable, Equatable, Sendable {
  var locale: String
  var title = ""
  var markdown = ""

  static let languages = ["en", "zh-CN", "zh-HK", "zh-TW"]
  static func name(_ code: String) -> String {
    switch code {
    case "zh-CN": "简体中文"
    case "zh-HK": "繁體中文（香港）"
    case "zh-TW": "繁體中文（台灣）"
    case "en": "English"
    default: code
    }
  }
}

struct BlogDocument: Codable, Equatable, Identifiable, Sendable {
  var id: UUID?
  var revision: Int?
  var publishedAt: String?
  var slug = ""
  var translations = [BlogTranslation(locale: "en")]
  var cover: String?
  var video: String?

  var valid: Bool {
    slug.count <= 120 && slug.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil
      && Set(translations.map(\.locale)).count == translations.count
      && !translations.isEmpty && translations.allSatisfy {
        BlogTranslation.languages.contains($0.locale) &&
        !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.title.utf16.count <= 240 && $0.markdown.utf16.count <= 150_000
      }
  }

  func payload(publish: Bool) throws -> Data {
    struct Edit: Encodable {
      let revision: Int?
      let slug: String
      let translations: [BlogTranslation]
      let cover: String?
      let video: String?
      let published: Bool
    }
    return try JSONEncoder().encode(Edit(revision: revision, slug: slug, translations: translations, cover: cover, video: video, published: publish))
  }
}

#if canImport(RxAuthSwift)
extension FlowcyAccount {
  func blogPage(offset: Int) async throws -> BlogPage {
    let data = try await blogRequest(offset: offset)
    return try JSONDecoder().decode(BlogPage.self, from: data)
  }

  func blogPost(_ id: UUID) async throws -> BlogDocument {
    let data = try await blogRequest("/" + id.uuidString)
    return try JSONDecoder().decode(BlogDocument.self, from: data)
  }

  func saveBlog(_ document: BlogDocument, publish: Bool) async throws -> BlogDocument {
    let body = try document.payload(publish: publish)
    let data = try await blogRequest(document.id.map { "/" + $0.uuidString } ?? "", body: body, update: document.id != nil)
    return try JSONDecoder().decode(BlogDocument.self, from: data)
  }

  func uploadBlogFile(_ url: URL, video: Bool) async throws -> String {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let info = try url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
    let types = video ? ["video/mp4", "video/webm"] : ["image/jpeg", "image/png", "image/webp", "image/gif"]
    guard let type = info.contentType?.preferredMIMEType, types.contains(type), let size = info.fileSize,
          size > 0, size <= (video ? 1024 : 20) * 1024 * 1024 else {
      throw APIError.http(400, video ? "Choose an MP4 or WebM video up to 1 GB." : "Choose a JPEG, PNG, GIF or WebP image up to 20 MB.")
    }
    struct Upload: Decodable { let uploadURL: URL; let path: String }
    let body = try JSONSerialization.data(withJSONObject: ["contentType": type, "size": size])
    let data = try await blogRequest("/uploads", body: body)
    let ticket = try JSONDecoder().decode(Upload.self, from: data)
    // Stream the file directly to storage. Never forward the account bearer token.
    var request = URLRequest(url: ticket.uploadURL, timeoutInterval: 900)
    request.httpMethod = "PUT"
    request.setValue(type, forHTTPHeaderField: "Content-Type")
    request.setValue(String(size), forHTTPHeaderField: "Content-Length")
    let (_, response) = try await URLSession.shared.upload(for: request, fromFile: url)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else { throw APIError.http(code, "The blog upload failed. Please retry.") }
    return ticket.path
  }
}

#endif

extension BlogDocument {
  var url: URL {
    FlowcyEndpoint.mediaBaseURL.appending(path: "\(translations.first?.locale ?? "en")/blog/\(slug)")
  }

  @MainActor mutating func attach(_ assets: [MediaAssetSnapshot], upload: (URL, Bool) async throws -> String) async throws {
    for asset in assets {
      let path = try await upload(asset.localFileURL, asset.kind.isVideoCompatible)
      if asset.kind.isVideoCompatible {
        video = path
      } else if cover == nil {
        cover = path
      } else {
        for i in translations.indices { translations[i].markdown += "\n\n![Image](\(path))" }
      }
    }
  }
}

extension PlatformComposition {
  /// Workflow reruns and the standard text editor own the primary translation.
  /// Blog settings own the URL, media and additional translations.
  var blogDocument: BlogDocument {
    let code: String
    switch languageCode {
    case "zh", "zh-Hans": code = "zh-CN"
    case "zh-Hant": code = "zh-TW"
    default: code = languageCode
    }
    let primary = BlogTranslation(locale: code, title: title, markdown: caption)
    if var saved = blogData.flatMap({ try? JSONDecoder().decode(BlogDocument.self, from: $0) }),
       !saved.translations.isEmpty {
      saved.translations[0] = primary
      return saved
    }
    let stem = title.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
      .prefix(96).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return BlogDocument(slug: stem.isEmpty ? "post-" + id.uuidString.lowercased() : stem, translations: [primary])
  }

  func applyBlog(_ document: BlogDocument) throws {
    guard let primary = document.translations.first else { return }
    let encoded = try JSONEncoder().encode(document)
    guard document != blogDocument || blogData == nil else { return }
    prepareForEdit()
    blogData = encoded
    title = primary.title
    languageCode = primary.locale
    caption = primary.markdown
  }
}

struct BlogConnector: PublishingConnector {
  let platform = PublishingPlatform.flowcyBlog
  var capabilities: ConnectorCapabilities {
    .init(platform: platform, supportedMediaKinds: [.image, .video, .renderedVideo],
          requiresCompanionBackend: false, requiresHostedMedia: false, isMetered: false,
          availabilityNote: "Connect an RxLab admin account to publish Markdown on Flowcy.",
          nativeMetrics: MetricKey.nativeKeys(for: platform))
  }

  func validate(composition: PlatformCompositionSnapshot, mediaAssets: [MediaAssetSnapshot],
                account: PublishingAccountSnapshot?) -> [CompositionValidationIssue] {
    var issues = [CompositionValidationIssue]()
    func block(_ code: String, _ message: String) {
      issues.append(.init(severity: .blocker, code: code, message: message, suggestedAction: "Review in Composer"))
    }
    if account?.publishingPermission.canDirectPublish != true { block("account", "Choose a Flowcy Blog account with publishing access.") }
    if composition.blog?.valid != true { block("blog", "Check the URL slug, language, title and Markdown for every translation.") }
    if composition.visibility != .publicPost { block("visibility", "Flowcy Blog supports public posts only.") }
    if mediaAssets.contains(where: { !$0.kind.isVideoCompatible && $0.kind != .image }) ||
       mediaAssets.map(\.id) != composition.mediaAssetIDs {
      block("media", "Check the attached blog images and video.")
    }
    if mediaAssets.count(where: { $0.kind.isVideoCompatible }) + (composition.blog?.video == nil ? 0 : 1) > 1 {
      block("video", "Choose only one video in Media or the Composer attachments.")
    }
    return issues
  }

  func publish(composition: PlatformCompositionSnapshot, mediaAssets: [MediaAssetSnapshot],
               account: PublishingAccountSnapshot, idempotencyKey: String) async throws -> PublishOutcome {
    guard var document = composition.blog, validate(composition: composition, mediaAssets: mediaAssets, account: account).isEmpty else {
      throw PublishingError.permissionRequired("Check the Flowcy Blog post and account.")
    }
    if account.isSimulated {
      return .init(state: .published, remotePostID: (document.id ?? composition.id).uuidString, remotePostURL: document.url.absoluteString, errorMessage: nil)
    }
    #if canImport(RxAuthSwift)
    return try await publishLive(document: &document, media: mediaAssets, account: account)
    #else
    throw PublishingError.missingAccount
    #endif
  }

  #if canImport(RxAuthSwift)
  @MainActor private func publishLive(document: inout BlogDocument, media: [MediaAssetSnapshot],
                                      account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    let client = FlowcyAccount.shared
    do {
      try client.requireBlogAccount(account.remoteAccountID)
      try await document.attach(media) { url, video in
        try client.requireBlogAccount(account.remoteAccountID)
        return try await client.uploadBlogFile(url, video: video)
      }
      try client.requireBlogAccount(account.remoteAccountID)
    } catch {
      return .init(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: error.localizedDescription)
    }
    do {
      let result = try await client.saveBlog(document, publish: true)
      return .init(state: .published, remotePostID: result.id?.uuidString, remotePostURL: result.url.absoluteString,
                   errorMessage: nil, blogRevision: result.revision)
    } catch APIError.http(let code, let message) where (400..<500).contains(code) {
      return .init(state: .rejected, remotePostID: nil, remotePostURL: nil, errorMessage: message)
    }
  }
  #endif

  func checkStatus(attemptID: UUID, idempotencyKey: String, remotePostID: String?,
                   account: PublishingAccountSnapshot) async throws -> PublishOutcome {
    if let remotePostID, let id = UUID(uuidString: remotePostID) {
      #if canImport(RxAuthSwift)
      try await FlowcyAccount.shared.requireBlogAccount(account.remoteAccountID)
      let post = try await FlowcyAccount.shared.blogPost(id)
      if post.publishedAt != nil {
        return .init(state: .published, remotePostID: remotePostID, remotePostURL: post.url.absoluteString, errorMessage: nil, blogRevision: post.revision)
      }
      #endif
    }
    return .init(state: .needsVerification, remotePostID: remotePostID, remotePostURL: nil, errorMessage: "Check the blog before resubmitting.")
  }

  func fetchAnalytics(postID: UUID, remotePostID: String, hoursSincePublish: Double,
                      account: PublishingAccountSnapshot) async throws -> AnalyticsFetchOutcome {
    if account.isSimulated {
      return .init(metrics: [.reads: 1240, .likes: 82, .averageStaySeconds: 96, .finishPercent: 74],
                   periodKind: .cumulative, remoteStatus: .live, analyticsState: .active, isProcessing: false, errorMessage: nil)
    }
    #if canImport(RxAuthSwift)
    guard let id = UUID(uuidString: remotePostID) else { throw PublishedLinkError.invalidSource }
    let summary = try await FlowcyAccount.shared.blogSummary(id: id, owner: account.remoteAccountID)
    return .init(metrics: summary.metrics, periodKind: .cumulative, remoteStatus: .live,
                 analyticsState: .active, isProcessing: false, errorMessage: nil)
    #else
    throw PublishingError.missingAccount
    #endif
  }
}

extension BlogSummary {
  var metrics: [MetricKey: Int?] {
    [.reads: reads, .likes: likes, .averageStaySeconds: Int(averageSeconds.rounded()), .finishPercent: Int((finishRate * 100).rounded())]
  }
}

#if canImport(RxAuthSwift)
extension FlowcyAccount {
  func requireBlogAccount(_ owner: String) throws {
    guard isSignedIn, user?.id == owner, !owner.isEmpty else {
      throw PublishingError.permissionRequired("Sign in with the RxLab account connected to this blog.")
    }
  }

  func blogSummary(id: UUID, owner: String) async throws -> BlogSummary {
    try requireBlogAccount(owner)
    var offset = 0
    while true {
      let page = try await blogPage(offset: offset)
      try requireBlogAccount(owner)
      if let post = page.posts.first(where: { $0.id == id && $0.publishedAt != nil }) { return post }
      guard let next = page.nextOffset, next > offset else { throw APIError.http(404, "Published blog post not found.") }
      offset = next
    }
  }
}
#endif
