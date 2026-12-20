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

  func localURL(in baseDirectory: URL = ManagedMediaStore.defaultDirectory) -> URL {
    baseDirectory.appending(path: relativeFilePath)
  }

  func fileExists(in baseDirectory: URL = ManagedMediaStore.defaultDirectory) -> Bool {
    FileManager.default.fileExists(atPath: localURL(in: baseDirectory).path)
  }
}
