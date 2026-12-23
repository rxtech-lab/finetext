import AppKit

/// A frame of a film and when it appears.
struct FilmFrame: @unchecked Sendable {
  let time: Double
  let image: CGImage
}

/// One image with evenly spaced frames, so an agent can look at a film without file access.
enum FilmContactSheet {
  static func jpeg(_ frames: [FilmFrame], maximumSize: Double = 480) -> Data? {
    guard let first = frames.first?.image else { return nil }
    let columns = 3, rows = (frames.count + 2) / 3, label = 22
    let scale = min(1, maximumSize / Double(max(first.width, first.height)))
    let width = max(1, Int(Double(first.width) * scale)), picture = max(1, Int(Double(first.height) * scale))
    let height = picture + label
    guard let context = CGContext(data: nil, width: width * columns, height: height * rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    defer { NSGraphicsContext.current = previous }
    for (index, frame) in frames.enumerated() {
      let x = index % columns * width, y = (rows - 1 - index / columns) * height
      context.draw(frame.image, in: CGRect(x: x, y: y, width: width, height: picture))
      NSAttributedString(string: String(format: "%.1fs", frame.time), attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white,
      ]).draw(at: CGPoint(x: x + 6, y: y + picture + 2))
    }
    guard let sheet = context.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: sheet).representation(using: .jpeg, properties: [.compressionFactor: 0.75])
  }
}
