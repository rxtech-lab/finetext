import Foundation
import SwiftData
import ImageIO
import UniformTypeIdentifiers

/// A content creation draft whose original text stays preserved independently of generated versions and edits.
@Model final class ContentDraft {
  var id = UUID()
  var title = ""
  var originalText = ""
  /// Binary plist mapping Markdown IDs to file extensions, or to bytes for older drafts.
  @Attribute(.externalStorage) var inlineImagesData: Data?

  var imageDirectory: URL {
    ManagedMediaStore.defaultDirectory.appending(path: "DraftImages/\(id.uuidString)", directoryHint: .isDirectory)
  }

  private var imageFiles: [String: URL] {
    guard let inlineImagesData,
          let extensions = try? PropertyListDecoder().decode([String: String].self, from: inlineImagesData)
    else { return [:] }
    var files: [String: URL] = [:]
    for (key, ext) in extensions {
      guard let uuid = UUID(uuidString: key), !ext.isEmpty, ext.allSatisfy({ $0.isLetter || $0.isNumber }) else { continue }
      files[key] = imageDirectory.appending(component: uuid.uuidString + "." + ext)
    }
    return files
  }

  var inlineImages: [String: Data] {
    guard let inlineImagesData else { return [:] }
    let files = imageFiles
    if files.isEmpty {
      return (try? PropertyListDecoder().decode([String: Data].self, from: inlineImagesData)) ?? [:]
    }
    var images = files.compactMapValues { try? Data(contentsOf: $0) }
    guard images.count < files.count, let modelContext else { return images }
    // Added on another device. Keep a local copy like the ones added here.
    for stored in storedImages(in: modelContext) {
      let key = stored.id.uuidString
      guard images[key] == nil, let file = files[key], let data = stored.data else { continue }
      images[key] = data
      try? FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
      try? data.write(to: file, options: .atomic)
    }
    return images
  }

  /// Adds the images iCloud doesn't have yet.
  func storeImages(_ images: [String: Data], in context: ModelContext) {
    let stored = Set(storedImages(in: context).map(\.id))
    for (key, data) in images {
      guard let id = UUID(uuidString: key), !stored.contains(id) else { continue }
      context.insert(DraftImage(id: id, draftID: self.id, data: data))
    }
  }

  /// Called only when attachments change. Never discard a paste if the media folder is unavailable.
  func replaceInlineImages(_ images: [String: Data]) {
    let previous = imageFiles
    // A saved version may still show an image that the current text doesn't.
    // The current text may show one that hasn't arrived from iCloud.
    let saved = [originalText] + (modelContext.map { versions(in: $0).map(\.text) } ?? [])
    let kept = Set(previous.keys.filter { key in
      images[key] == nil && saved.contains { $0.contains(DraftImageReference.marker(key)) }
    })
    var extensions: [String: String] = [:]
    do {
      if !images.isEmpty {
        try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
      }
      for (key, data) in images {
        if let file = previous[key], FileManager.default.fileExists(atPath: file.path) {
          extensions[key] = file.pathExtension
          continue
        }
        guard let uuid = UUID(uuidString: key),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else { throw CocoaError(.fileReadCorruptFile) }
        let ext = UTType(type as String)?.preferredFilenameExtension ?? "img"
        try data.write(to: imageDirectory.appending(component: uuid.uuidString + "." + ext), options: .atomic)
        extensions[key] = ext
      }
      for key in kept { extensions[key] = previous[key]?.pathExtension }
      inlineImagesData = extensions.isEmpty ? nil : try PropertyListEncoder().encode(extensions)
      if let modelContext { storeImages(images, in: modelContext) }
    } catch {
      inlineImagesData = try? PropertyListEncoder().encode(images)
    }

    // Undo keeps the original bytes in the attachment. Only unlink after the new draft is durable.
    let removed = previous.filter { images[$0.key] == nil && !kept.contains($0.key) }
    guard !removed.isEmpty, let modelContext else { return }
    for stored in storedImages(in: modelContext) where removed[stored.id.uuidString] != nil { modelContext.delete(stored) }
    guard (try? modelContext.save()) != nil else { return }
    for file in removed.values { try? FileManager.default.removeItem(at: file) }
  }

  var textMarkdown: String {
    DraftReferenceLinks.removingInternal(from: DraftImageReference.removingImages(from: originalText))
  }

  /// JSON `[DraftReference]`. Read and write it through `references`.
  var referencesData: Data?
  /// The Update Draft step that created this draft, so later passes of the same run update it.
  var sourceRunID: UUID?
  var sourceStepID: UUID?

  var createdAt = Date.now
  var updatedAt = Date.now
  var selectedWorkflowID: UUID?
  var selectedWorkflowVersionNumber: Int?
  /// Comma-separated `PublishingPlatform.rawValue` enabled for this draft's run ("Run for").
  var enabledPlatformsRaw = "x,linkedin,youtube"
  /// JSON-encoded temporary branch overrides (adding a branch in New Text does not mutate the saved flow).
  var temporaryBranchesData: Data?
  var latestRunID: UUID?
  /// Optional bridge to an existing legacy `RefinementSession`.
  var legacySessionID: UUID?
  /// Optional folder grouping ID (`DraftFolder.id`). Nil means ungrouped.
  var folderID: UUID?
  var isArchived = false

  init(title: String = "", originalText: String = "", workflowID: UUID? = nil, enabledPlatforms: [PublishingPlatform] = [.x, .linkedin, .youtube], folderID: UUID? = nil) {
    self.title = title
    self.originalText = originalText
    self.selectedWorkflowID = workflowID
    self.enabledPlatformsRaw = enabledPlatforms.map(\.rawValue).joined(separator: ",")
    self.folderID = folderID
  }

  /// Visible plain text derived from the draft's canonical Markdown source.
  var plainText: String {
    DraftMarkdown.plainText(fromMarkdown: textMarkdown)
  }

  var displayTitle: String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { return trimmed }
    let firstLine = plainText.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? ""
    return firstLine.isEmpty ? "Untitled Draft" : String(firstLine.prefix(64))
  }

  var enabledPlatforms: [PublishingPlatform] {
    get {
      enabledPlatformsRaw
        .split(separator: ",")
        .compactMap { PublishingPlatform(rawValue: String($0)) }
    }
    set {
      var seen = Set<PublishingPlatform>()
      let unique = newValue.filter { seen.insert($0).inserted }
      enabledPlatformsRaw = unique.map(\.rawValue).joined(separator: ",")
    }
  }

  func removeFlowPlatforms(_ removed: Set<PublishingPlatform>) {
    let inherited = removed.subtracting(temporaryBranches.map(\.platform))
    if enabledPlatforms.contains(where: inherited.contains) {
      enabledPlatforms.removeAll(where: inherited.contains)
    }
  }

  var temporaryBranches: [TemporaryBranchOverride] {
    get {
      guard let temporaryBranchesData else { return [] }
      return (try? JSONDecoder().decode([TemporaryBranchOverride].self, from: temporaryBranchesData)) ?? []
    }
    set {
      temporaryBranchesData = try? JSONEncoder().encode(newValue)
    }
  }

  /// Exportable plain-text/markdown snapshot usable even during a temporary session.
  func exportMarkdown() -> String {
    let platforms = enabledPlatforms.map(\.displayName).joined(separator: ", ")
    let sources = references.map { reference in
      var line = "- " + (reference.webURL.map { "[\(reference.displayTitle)](\($0.absoluteString))" } ?? reference.displayTitle)
      if !reference.quote.isEmpty { line += "\n  > " + reference.quote.split(whereSeparator: \.isNewline).joined(separator: "\n  > ") }
      if !reference.note.isEmpty { line += "\n  " + reference.note.split(whereSeparator: \.isNewline).joined(separator: "\n  ") }
      return line
    }
    return """
    # \(displayTitle)

    - Updated: \(updatedAt.ISO8601Format())
    - Platforms: \(platforms.isEmpty ? "None" : platforms)

    ## Original Text

    \(DraftImageReference.export(DraftReferenceLinks.removingInternal(from: originalText), images: inlineImages))
    """ + (sources.isEmpty ? "" : "\n\n## References\n\n" + sources.joined(separator: "\n"))
  }
}

/// A movie stays in the device's Media Library. Never copy its bytes into synced text or undo.
enum DraftVideoReference {
  static let pattern = try! NSRegularExpression(pattern: #"!\[Video\]\[finetext-([0-9A-F-]{36})\]"#)
  static func marker(_ id: UUID) -> String { "![Video][finetext-\(id.uuidString)]" }
}

/// A picture or video shown in a draft, and the text it follows.
struct DraftMediaReference: Hashable, Sendable {
  let assetID: UUID
  let kind: MediaAssetKind
  let title: String
  var context = ""
}

/// Reference-style Markdown keeps edits small even for large screenshots.
enum DraftImageReference {
  static let pattern = try! NSRegularExpression(pattern: #"!\[Image\]\[finetext-([0-9A-F-]{36})\]"#)
  static let mediaPattern = try! NSRegularExpression(pattern: #"!\[(Image|Video)\]\[finetext-([0-9A-F-]{36})\]"#)

  static func marker(_ id: String) -> String { "![Image][finetext-\(id)]" }

  /// The draft's media in reading order, each once, with the end of the paragraph before it.
  static func media(in markdown: String) -> [(kind: MediaAssetKind, id: String, context: String)] {
    let text = markdown as NSString
    var seen = Set<String>()
    return mediaPattern.matches(in: markdown, range: NSRange(location: 0, length: text.length)).compactMap { match in
      let id = text.substring(with: match.range(at: 2))
      guard seen.insert(id).inserted else { return nil }
      let before = DraftReferenceLinks.removingInternal(from: removingImages(from: text.substring(to: match.range.location)))
      let paragraph = before.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) } ?? ""
      return (text.substring(with: match.range(at: 1)) == "Video" ? .video : .image, id, String(paragraph.suffix(160)).trimmed)
    }
  }

  static func removingImages(from markdown: String) -> String {
    guard markdown.contains("][finetext-") else { return markdown }
    return mediaPattern.stringByReplacingMatches(in: markdown, range: NSRange(markdown.startIndex..., in: markdown), withTemplate: "")
  }

  /// Flows work on text alone. Keep the media of the draft they write back to.
  static func keepingImages(of previous: String, in text: String) -> String {
    guard previous.contains("][finetext-") else { return text }
    let markers = mediaPattern.matches(in: previous, range: NSRange(previous.startIndex..., in: previous))
      .compactMap { Range($0.range, in: previous).map { String(previous[$0]) } }
      .filter { !text.contains($0) }
    return ([text] + markers).joined(separator: "\n\n")
  }

  static func export(_ markdown: String, images: [String: Data]) -> String {
    // A Markdown export can leave this Mac. Don't expose local paths or internal movie identifiers.
    var result = DraftVideoReference.pattern.stringByReplacingMatches(
      in: markdown, range: NSRange(markdown.startIndex..., in: markdown),
      withTemplate: "[Video in FineText Media Library]"
    )
    for (id, data) in images where markdown.contains(marker(id)) {
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source),
            let mime = UTType(type as String)?.preferredMIMEType else { continue }
      result += "\n\n[finetext-\(id)]: data:\(mime);base64,\(data.base64EncodedString())"
    }
    return result
  }
}

/// Session-only selections. Composer follows the last editor until it picks its own draft.
struct StudioDraftSelections {
  struct Selection {
    var draftID: UUID?
    var workflowID: UUID?
  }

  var drafts = Selection()
  var flows = Selection()
  var composer = Selection()
  var mediaDraftID: UUID?
  var analyticsDraftID: UUID?
  enum Editor { case drafts, flows, composer }
  var editor: Editor = .drafts

  var active: Selection {
    get {
      switch editor {
      case .drafts: drafts
      case .flows: flows
      case .composer: composer
      }
    }
    set {
      switch editor {
      case .drafts: drafts = newValue
      case .flows: flows = newValue
      case .composer: composer = newValue
      }
    }
  }

  mutating func selectComposerDraft(_ draft: ContentDraft) {
    composer = Selection(draftID: draft.id, workflowID: draft.selectedWorkflowID)
    editor = .composer
  }

  mutating func selectDraft(_ draft: ContentDraft) {
    drafts = Selection(draftID: draft.id, workflowID: draft.selectedWorkflowID)
  }

  /// Keep the current flow and any unsaved steps when switching inputs.
  mutating func selectFlowDraft(_ draft: ContentDraft) {
    flows.draftID = draft.id
  }

  /// Initialize empty selections and replace deleted drafts without following list reordering.
  mutating func reconcile(with available: [ContentDraft]) {
    let first = available.first
    if !available.contains(where: { $0.id == drafts.draftID }) {
      drafts = Selection(draftID: first?.id, workflowID: first?.selectedWorkflowID)
    }
    if !available.contains(where: { $0.id == composer.draftID }) {
      composer = drafts
    }
    if !available.contains(where: { $0.id == mediaDraftID }) {
      mediaDraftID = nil
    }
    if !available.contains(where: { $0.id == analyticsDraftID }) {
      analyticsDraftID = nil
    }
    if !available.contains(where: { $0.id == flows.draftID }) {
      flows.draftID = first?.id
      if flows.workflowID == nil { flows.workflowID = first?.selectedWorkflowID }
    }
  }
}

struct TemporaryBranchOverride: Codable, Hashable, Identifiable, Sendable {
  var id = UUID()
  var platform: PublishingPlatform
  var customPlatform: CustomPlatform?
  var presetID: String?
  var languageCode: String?
  var customInstructions: String
  var includeMedia: Bool
  var wordLimit: Int?

  init(platform: PublishingPlatform, languageCode: String? = nil, customInstructions: String = "", includeMedia: Bool = false,
       wordLimit: Int? = nil) {
    self.platform = platform
    self.languageCode = languageCode
    self.customInstructions = customInstructions
    self.includeMedia = includeMedia
    self.wordLimit = wordLimit
  }
}
