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
    default: "English"
    }
  }
}

struct BlogDocument: Decodable, Equatable, Identifiable, Sendable {
  var id: UUID?
  var revision: Int?
  var publishedAt: String?
  var slug = ""
  var translations = [BlogTranslation(locale: "en")]
  var cover: String?
  var video: String?

  var valid: Bool {
    slug.count <= 120 && slug.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil
      && !translations.isEmpty && translations.allSatisfy {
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

extension FlowcyAccount {
  func blogPage(offset: Int) async throws -> BlogPage {
    let data = try await blogRequest(offset: offset)
    return try JSONDecoder().decode(BlogPage.self, from: data)
  }

  func blogPost(_ id: UUID) async throws -> BlogDocument {
    let data = try await blogRequest("/" + id.uuidString)
    return try JSONDecoder().decode(BlogDocument.self, from: data)
  }

  func saveBlog(_ document: BlogDocument, publish: Bool) async throws {
    let body = try document.payload(publish: publish)
    _ = try await blogRequest(document.id.map { "/" + $0.uuidString } ?? "", body: body, update: document.id != nil)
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
