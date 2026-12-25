#if canImport(AppKit)
import AppKit
#endif
import Foundation
import SwiftData

enum MediaAssetKind: String, CaseIterable, Codable, Identifiable, Sendable {
  case image
  case video
  case audio
  case narration
  case music
  case renderedVideo

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .image: "Image"
    case .video: "Video"
    case .audio: "Audio"
    case .narration: "Narration"
    case .music: "Music"
    case .renderedVideo: "Rendered Video"
    }
  }

  var symbolName: String {
    switch self {
    case .image: "photo"
    case .video: "film"
    case .audio: "waveform"
    case .narration: "mic"
    case .music: "music.note"
    case .renderedVideo: "film.stack"
    }
  }

  var isVideoCompatible: Bool {
    self == .video || self == .renderedVideo
  }

  var isAudioCompatible: Bool {
    self == .audio || self == .narration || self == .music
  }

  var copyActionTitle: String {
    switch self {
    case .image: "Copy Image"
    case .video, .renderedVideo: "Copy Video"
    case .audio, .narration, .music: "Copy Audio"
    }
  }
}

enum MediaAssetSource: String, CaseIterable, Codable, Sendable {
  case filmStudio
  case fineTextImage
  case imported
  case rendered

  var displayName: String {
    switch self {
    case .filmStudio: "Film Studio"
    case .fineTextImage: "FineText Image"
    case .imported: "Imported"
    case .rendered: "Rendered Export"
    }
  }
}

/// One recording placed on a film's timeline. A narration or score can have several.
struct FilmTrackPart: Codable, Hashable, Sendable {
  /// Film Studio timeline source.
  let source: String
  var start, duration: Double
  /// The whole recording, which can be longer than the part that plays.
  var length: Double
  /// The words spoken, or the music direction.
  var text: String
  /// Resolved when loaded, because the media folder can move.
  var fileURL: URL?

  private enum CodingKeys: String, CodingKey { case source, start, duration, length, text }
}

/// Managed local copy of generated or imported media, retaining Film Studio identifiers for later round-trip editing.
@Model final class MediaAsset {
  var id = UUID()
  var draftID: UUID?
  var runID: UUID?
  var kindRaw = MediaAssetKind.image.rawValue
  var title = ""
  var relativeFilePath = ""
  var mimeType = "application/octet-stream"
  var durationSeconds: Double?
  var width: Int?
  var height: Int?
  var fileSizeBytes: Int64 = 0
  var sourceRaw = MediaAssetSource.imported.rawValue
  var filmStudioDocumentID: String?
  var filmStudioAssetID: String?
  var createdAt = Date.now
  var updatedAt = Date.now

  init(
    draftID: UUID? = nil,
    runID: UUID? = nil,
    kind: MediaAssetKind,
    title: String,
    relativeFilePath: String,
    mimeType: String,
    source: MediaAssetSource,
    durationSeconds: Double? = nil,
    width: Int? = nil,
    height: Int? = nil,
    fileSizeBytes: Int64 = 0,
    filmStudioDocumentID: String? = nil,
    filmStudioAssetID: String? = nil
  ) {
    self.draftID = draftID
    self.runID = runID
    self.kindRaw = kind.rawValue
    self.title = title
    self.relativeFilePath = relativeFilePath
    self.mimeType = mimeType
    self.sourceRaw = source.rawValue
    self.durationSeconds = durationSeconds
    self.width = width
    self.height = height
    self.fileSizeBytes = fileSizeBytes
    self.filmStudioDocumentID = filmStudioDocumentID
    self.filmStudioAssetID = filmStudioAssetID
  }

  var kind: MediaAssetKind {
    get { MediaAssetKind(rawValue: kindRaw) ?? .image }
    set { kindRaw = newValue.rawValue }
  }

  var source: MediaAssetSource {
    get { MediaAssetSource(rawValue: sourceRaw) ?? .imported }
    set { sourceRaw = newValue.rawValue }
  }

  /// Motion videos in drafts play from their composition. The file holds that instead of a rendered movie.
  static let liveMotionExtension = "motion"
  var isLiveMotion: Bool { relativeFilePath.hasSuffix("." + Self.liveMotionExtension) }

  func localURL(in baseDirectory: URL = ManagedMediaStore.defaultDirectory) -> URL {
    baseDirectory.appending(path: relativeFilePath)
  }

  func captionURL(in baseDirectory: URL = ManagedMediaStore.defaultDirectory, extension ext: String = "srt") -> URL {
    localURL(in: baseDirectory).deletingPathExtension().appendingPathExtension(ext)
  }

  func captionFiles(_ format: CaptionFormat = .both, in directory: URL = ManagedMediaStore.defaultDirectory) -> [URL] {
    guard kind.isVideoCompatible else { return [] }
    return format.extensions.map { captionURL(in: directory, extension: $0) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  /// Every recording of a multi-part track keeps the whole arrangement, so removing one from the library doesn't lose it.
  func trackURL(in baseDirectory: URL = ManagedMediaStore.defaultDirectory) -> URL {
    localURL(in: baseDirectory).deletingPathExtension().appendingPathExtension("track.json")
  }

  /// The arrangement this recording belongs to, with files found among `assets`. Empty for a single recording.
  func trackParts(among assets: [MediaAsset], in baseDirectory: URL = ManagedMediaStore.defaultDirectory) -> [FilmTrackPart] {
    guard kind.isAudioCompatible, let data = try? Data(contentsOf: trackURL(in: baseDirectory)),
          var parts = try? JSONDecoder().decode([FilmTrackPart].self, from: data) else { return [] }
    for index in parts.indices {
      parts[index].fileURL = assets.first {
        $0.filmStudioAssetID == parts[index].source && $0.filmStudioDocumentID == filmStudioDocumentID
      }?.localURL(in: baseDirectory)
    }
    return parts
  }

  func fileExists(in baseDirectory: URL = ManagedMediaStore.defaultDirectory) -> Bool {
    FileManager.default.fileExists(atPath: localURL(in: baseDirectory).path)
  }

  /// Resolve the whole selection before editing a post. A live project can only reuse an existing export.
  static func savedPostFiles(_ ids: [UUID], for draftID: UUID, in library: [MediaAsset],
                             directory: URL = ManagedMediaStore.defaultDirectory) throws -> [UUID] {
    try ids.map { id in
      guard let asset = library.first(where: { $0.id == id && $0.draftID == draftID }),
            asset.kind == .image || asset.kind.isVideoCompatible else {
        throw AttachmentError("No image or video \(id) belongs to this draft.")
      }
      if asset.isLiveMotion {
        guard let movie = library.first(where: {
          $0.draftID == draftID && $0.kind == .renderedVideo && $0.filmStudioAssetID == "live:" + id.uuidString
            && $0.fileExists(in: directory)
        }) else { throw AttachmentError("No saved render for \(asset.title).") }
        return movie.id
      }
      guard !asset.relativeFilePath.isEmpty, asset.fileExists(in: directory) else {
        throw AttachmentError("The saved file for \(asset.title) is missing.")
      }
      return asset.id
    }
  }

  private struct AttachmentError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}

#if canImport(AppKit)
/// Copies images, animated GIFs, videos, and audio to macOS pasteboard in web-friendly formats.
enum MediaClipboard {
  private static let gifPasteboardType = NSPasteboard.PasteboardType("com.compuserve.gif")
  private static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  private static let gif87a: [UInt8] = [0x47, 0x49, 0x46, 0x38, 0x37, 0x61]
  private static let gif89a: [UInt8] = [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]

  private static func isPNG(_ data: Data) -> Bool {
    data.count >= pngMagic.count && data.prefix(pngMagic.count).elementsEqual(pngMagic)
  }

  private static func isGIF(_ data: Data) -> Bool {
    data.count >= 6 && (data.prefix(6).elementsEqual(gif87a) || data.prefix(6).elementsEqual(gif89a))
  }

  /// Writes pure image data (PNG + TIFF, plus GIF when animated) so web composers paste an image rather than a file path.
  @MainActor @discardableResult
  static func copyImageData(_ data: Data, to pasteboard: NSPasteboard = .general) -> Bool {
    guard let image = NSImage(data: data) else { return false }
    let tiffData = image.tiffRepresentation
    let pngData: Data?
    if isPNG(data) {
      pngData = data
    } else if let tiffData, let bitmap = NSBitmapImageRep(data: tiffData) {
      pngData = bitmap.representation(using: .png, properties: [:])
    } else {
      pngData = nil
    }

    let item = NSPasteboardItem()
    var wrote = false
    if let pngData {
      wrote = item.setData(pngData, forType: .png) || wrote
    }
    if isGIF(data) {
      wrote = item.setData(data, forType: gifPasteboardType) || wrote
    }
    if let tiffData {
      wrote = item.setData(tiffData, forType: .tiff) || wrote
    }
    guard wrote else { return false }
    pasteboard.clearContents()
    return pasteboard.writeObjects([item])
  }

  /// Writes a local file reference for video/audio uploads or Finder pasting.
  @MainActor @discardableResult
  static func copyFileURL(_ url: URL, to pasteboard: NSPasteboard = .general) -> Bool {
    guard FileManager.default.fileExists(atPath: url.path) else { return false }
    pasteboard.clearContents()
    return pasteboard.writeObjects([url as NSURL])
  }

  /// Copies a `MediaAsset`: raster PNG/TIFF/GIF for images (direct paste into web composers) and file URL for video/audio.
  @MainActor @discardableResult
  static func copyAsset(
    _ asset: MediaAsset,
    in baseDirectory: URL = ManagedMediaStore.defaultDirectory,
    to pasteboard: NSPasteboard = .general
  ) -> Bool {
    let url = asset.localURL(in: baseDirectory)
    guard FileManager.default.fileExists(atPath: url.path) else { return false }
    if asset.kind == .image, let data = try? Data(contentsOf: url), copyImageData(data, to: pasteboard) {
      return true
    }
    return copyFileURL(url, to: pasteboard)
  }

  /// Downloads or reads an image URL and copies its PNG/TIFF representation for web pasting.
  static func copyImage(from url: URL) async -> Bool {
    let data: Data?
    if url.isFileURL {
      data = try? Data(contentsOf: url)
    } else {
      data = try? await URLSession.shared.data(from: url).0
    }
    guard let data else { return false }
    return await MainActor.run { copyImageData(data) }
  }
}
#endif
