import Foundation
import Darwin

struct WritingSource: Codable, Hashable, Sendable {
  let title: String
  let url: URL
  let passage: String
}

/// Isolated from the model. Only search results and links supplied by the author can become sources.
struct EvidenceClient: Sendable {
  var search: @Sendable (String) async throws -> [WritingSource]
  var page: @Sendable (URL) async throws -> WritingSource = readPage
  var searchAvailable: @MainActor @Sendable () -> Bool = { true }

  static let signedOut = Self(search: { _ in throw CheckError(LocalizableKey.flowcySignInRequired.string) },
                              searchAvailable: { false })

  static func flowcy(
    isSignedIn: @escaping @MainActor @Sendable () -> Bool,
    postSearch: @escaping @Sendable (Data) async throws -> Data
  ) -> Self {
    Self(search: { query in
      struct Request: Encodable {
        let query: String
        let limit: Int
      }
      let body = try JSONEncoder().encode(Request(query: query.trimmed, limit: 5))
      let data = try await postSearch(body)
      return try decodeSearch(data)
    }, searchAvailable: isSignedIn)
  }

  private static func decodeSearch(_ data: Data) throws -> [WritingSource] {
    struct Hit: Decodable {
      let title: String?
      let url: String
      let description: String?
    }
    struct Response: Decodable { let results: [Hit] }
    let response = try JSONDecoder().decode(Response.self, from: data)
    return response.results.prefix(5).compactMap { hit in
      guard let url = URL(string: hit.url), isWebLink(url), let host = url.host, !host.isEmpty,
            let excerpt = hit.description?.trimmed, !excerpt.isEmpty else { return nil }
      let title = hit.title?.trimmed ?? ""
      return WritingSource(title: title.isEmpty ? host : String(title.prefix(300)), url: url, passage: String(excerpt.prefix(1200)))
    }
  }

  static func links(in text: String) -> [URL] {
    guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
    var seen = Set<URL>()
    return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
      guard let range = Range(match.range, in: text), text[range].lowercased().hasPrefix("http"),
            let url = match.url, isWebLink(url), seen.insert(url).inserted else { return nil }
      return url
    }
  }

  static func isWebLink(_ url: URL) -> Bool {
    ["https", "http"].contains(url.scheme?.lowercased()) && url.host != nil && url.user == nil && url.password == nil
  }

  static func readPage(_ url: URL) async throws -> WritingSource {
    guard isWebLink(url), url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
          let host = url.host?.lowercased(), host.contains("."), host.contains(where: \.isLetter),
          !host.hasSuffix(".local"), !host.hasSuffix(".localhost"), publicHost(host) else {
      throw CheckError("Use a public HTTPS source page.")
    }
    let bytes = try await download(URLRequest(url: url), types: ["text/html", "application/xhtml+xml", "text/plain"])
    let text = readableText(String(decoding: bytes, as: UTF8.self))
    guard !text.isEmpty else { throw CheckError("No readable text on this page.") }
    return WritingSource(title: host, url: url, passage: String(text.prefix(8000)))
  }

  // Reject local and special-use destinations, including names resolving to private networks.
  private static func publicHost(_ host: String) -> Bool {
    var result: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, nil, &result) == 0, let first = result else { return false }
    defer { freeaddrinfo(first) }
    var entry = result
    while let info = entry?.pointee {
      guard let address = info.ai_addr else { return false }
      switch info.ai_family {
      case AF_INET:
        let ip = UnsafeRawPointer(address).load(as: sockaddr_in.self).sin_addr.s_addr.bigEndian
        let a = ip >> 24, b = (ip >> 16) & 255
        if [0, 10, 127].contains(a) || a >= 224 || a == 169 && b == 254 || a == 172 && (16...31).contains(b)
          || a == 192 && (b == 168 || b == 0) || a == 100 && (64...127).contains(b)
        { return false }
        // HTTPS proxies can map public domain names to synthetic 198.18/15 addresses.
        // Require named hosts above and let URLSession verify the hostname and TLS certificate.
      case AF_INET6:
        let ip = UnsafeRawPointer(address).load(as: sockaddr_in6.self).sin6_addr
        guard ip.__u6_addr.__u6_addr8.0 & 0xe0 == 0x20 else { return false }
      default: return false
      }
      entry = info.ai_next
    }
    return true
  }

  static func readableText(_ html: String) -> String {
    html.replacingOccurrences(of: #"(?is)<(script|style|noscript|svg)\b[^>]*>.*?</\1\s*>"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmed
  }

  private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
      completionHandler(nil)
    }
  }

  private static func download(_ request: URLRequest, types: Set<String>) async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 15
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw CheckError("Request failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)). Check the URL or search access.")
    }
    guard types.contains(response.mimeType ?? "") else { throw CheckError("Unsupported source format.") }
    var data = Data()
    for try await byte in bytes {
      data.append(byte)
      if data.count >= 1_000_000 { break }
    }
    return data
  }
}

struct CheckError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
