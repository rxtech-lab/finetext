import Foundation

enum LinkedInMediaUpload {
  static func validate(_ assets: [MediaAssetSnapshot], selected: [UUID]) -> String? {
    guard selected.count == assets.count, Set(selected) == Set(assets.map(\.id)) else {
      return "A LinkedIn attachment is missing. Reselect your media before publishing."
    }
    guard assets.count <= 20, assets.allSatisfy({ $0.kind == .image }) ||
            (assets.count == 1 && assets[0].kind.isVideoCompatible) else {
      return "Choose up to 20 images or one video for LinkedIn."
    }
    for asset in assets {
      let url = asset.localFileURL
      guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true, (values.fileSize ?? 0) > 0,
            FileManager.default.isReadableFile(atPath: url.path) else {
        return "“\(asset.title)” is missing, empty or unreadable. Reselect the file."
      }
      let ext = url.pathExtension.lowercased()
      if asset.kind == .image {
        guard ["jpg", "jpeg", "png", "gif"].contains(ext) else {
          return "Choose a JPEG, PNG or GIF image for LinkedIn."
        }
      } else if ext != "mp4" {
        return "Export “\(asset.title)” as an MP4 video for LinkedIn."
      }
    }
    return nil
  }
}
