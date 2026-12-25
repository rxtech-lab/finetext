/// Primary navigation destinations in FineText's three-column main window.
enum StudioDestination: String, CaseIterable, Identifiable, Hashable, Sendable {
  case insights
  case drafts
  case menuBarHistory
  case flows
  case mediaLibrary
  case composer
  case published
  case blog
  case accounts

  var id: String { rawValue }

  var title: String {
    switch self {
    case .drafts: "Drafts"
    case .menuBarHistory: LocalizableKey.menuBarHistory.string
    case .flows: "Flows"
    case .mediaLibrary: "Media Library"
    case .composer: "Composer"
    case .published: "Published"
    case .insights: "Insights"
    case .blog: "Flowcy Blog"
    case .accounts: "Accounts"
    }
  }

  var symbolName: String {
    switch self {
    case .drafts: "square.and.pencil"
    case .menuBarHistory: "clock.arrow.circlepath"
    case .flows: "arrow.triangle.branch"
    case .mediaLibrary: "photo.on.rectangle.angled"
    case .composer: "paperplane"
    case .published: "checkmark.circle"
    case .insights: "chart.line.uptrend.xyaxis"
    case .blog: "newspaper"
    case .accounts: "person.crop.circle"
    }
  }
}
