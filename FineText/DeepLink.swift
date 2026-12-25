import Foundation

enum SettingsTab: String, CaseIterable {
  case general, platforms, providers, agents, flowcy, local, humanizer, mcp
}

/// Navigation only: links never start generation, downloads, or account actions.
enum DeepLink: Equatable {
  case rewrite
  case agent
  case settings(SettingsTab)
  case huggingFace
  case studio(String)
  /// A clicked notification. No URL leads here.
  case generation(id: UUID, draftID: UUID)

  init?(url: URL) {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme?.lowercased() == "finetext",
          parts.user == nil, parts.password == nil, parts.port == nil,
          parts.query == nil, parts.fragment == nil else { return nil }
    switch (parts.host?.lowercased(), parts.path) {
    case ("rewrite", ""), ("rewrite", "/"): self = .rewrite
    case ("agent", ""), ("agent", "/"): self = .agent
    case ("drafts", ""), ("drafts", "/"): self = .studio("drafts")
    case ("flows", ""), ("flows", "/"): self = .studio("flows")
    case ("media", ""), ("media", "/"): self = .studio("mediaLibrary")
    case ("composer", ""), ("composer", "/"): self = .studio("composer")
    case ("published", ""), ("published", "/"): self = .studio("published")
    case ("insights", ""), ("insights", "/"): self = .studio("insights")
    case ("accounts", ""), ("accounts", "/"): self = .studio("accounts")
    case ("settings", ""), ("settings", "/"): self = .settings(.general)
    case ("settings", "/local/hugging-face"): self = .huggingFace
    case ("settings", let path):
      guard path.hasPrefix("/"), let tab = SettingsTab(rawValue: String(path.dropFirst())) else { return nil }
      self = .settings(tab)
    default: return nil
    }
  }
}
