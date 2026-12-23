import Foundation

/// A card introducing a feature. Seen cards are remembered by `slug`, so an update shows only new ones.
struct WhatsNewFeature: Identifiable, Sendable {
  /// Hand-authored and permanent. Changing it shows the card again.
  let slug: String
  let title: LocalizableKey
  let detail: LocalizableKey
  /// Artwork in `Resources/Welcome/public`, shared with the tour.
  let art: String
  let badge: String
  let highlights: [Highlight]

  var id: String { slug }

  struct Highlight: Sendable {
    let symbol: String
    let text: LocalizableKey
  }

  /// Oldest first. Append new cards with a unique slug.
  static let all: [WhatsNewFeature] = [
    WhatsNewFeature(
      slug: "writing-checks", title: .newChecks, detail: .newChecksDetail, art: "pen", badge: "check",
      highlights: [
        .init(symbol: "text.badge.checkmark", text: .newChecksOpen),
        .init(symbol: "globe", text: .newChecksSources),
        .init(symbol: "hand.raised", text: .newChecksReview),
      ]),
    WhatsNewFeature(
      slug: "video-translation", title: .newVideo, detail: .newVideoDetail, art: "coast", badge: "translation",
      highlights: [
        .init(symbol: "contextualmenu.and.cursorarrow", text: .newVideoOpen),
        .init(symbol: "captions.bubble", text: .newVideoParts),
        .init(symbol: "film.stack", text: .newVideoCopy),
      ]),
    WhatsNewFeature(
      slug: "draft-picker", title: .newPicker, detail: .newPickerDetail, art: "type", badge: "sparkle",
      highlights: [
        .init(symbol: "magnifyingglass", text: .newPickerOpen),
        .init(symbol: "tray.full", text: .newPickerAll),
      ]),
  ]

  static func unseen(in store: UserDefaults) -> [WhatsNewFeature] {
    let seen = Set(store.stringArray(forKey: DefaultsKey.seenWhatsNew) ?? [])
    return all.filter { !seen.contains($0.slug) }
  }

  static func markSeen(_ features: [WhatsNewFeature], in store: UserDefaults) {
    let seen = Set(store.stringArray(forKey: DefaultsKey.seenWhatsNew) ?? [])
    store.set(seen.union(features.map(\.slug)).sorted(), forKey: DefaultsKey.seenWhatsNew)
  }
}

/// The introduction shown over the workspace. One value drives one sheet, so the two never compete.
enum IntroSheet: Identifiable {
  case welcome
  case whatsNew([WhatsNewFeature])

  var id: String {
    switch self {
    case .welcome: "welcome"
    case .whatsNew: "whatsNew"
    }
  }

  /// Call before the stores load, while saved settings still tell an update from a new install.
  static func atLaunch(store: UserDefaults) -> IntroSheet? {
    guard store.bool(forKey: DefaultsKey.hasSeenWelcome) else {
      // Nothing is "new" to a first-time user. People updating from a version without
      // the tour see the tour now and the cards on their next launch.
      let isUpdate = [DefaultsKey.preferences, DefaultsKey.providers, DefaultsKey.localModels]
        .contains { store.object(forKey: $0) != nil }
      if !isUpdate { WhatsNewFeature.markSeen(WhatsNewFeature.all, in: store) }
      return .welcome
    }
    let unseen = WhatsNewFeature.unseen(in: store)
    return unseen.isEmpty ? nil : .whatsNew(unseen)
  }
}
