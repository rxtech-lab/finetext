import Foundation

enum LinkedInPublishingTests {
  @MainActor static func run(in directory: URL) async throws {
    let account = PublishingAccountSnapshot(PublishingAccount(
      platform: .linkedin, handle: "test", displayName: "Test", remoteAccountID: "urn:li:person:test"
    ))
    let post = PlatformComposition(draftID: UUID(), platform: .linkedin, caption: "Test caption")
    func asset(_ name: String, _ kind: MediaAssetKind, _ data: Data? = nil) throws -> MediaAssetSnapshot {
      let model = MediaAsset(kind: kind, title: name, relativeFilePath: name,
                             mimeType: kind == .image ? "image/png" : "video/mp4", source: .imported)
      let snapshot = MediaAssetSnapshot(model, directory: directory)
      try data?.write(to: snapshot.localFileURL)
      return snapshot
    }
    let one = try asset("first.png", .image, Data([1]))
    let two = try asset("second.png", .image, Data([2]))
    let video = try asset("movie.mp4", .video, Data([0, 1, 2, 3, 4]))
    let render = try asset("render.mp4", .renderedVideo, Data([0, 1, 2, 3, 4]))
    let missing = try asset("missing.png", .image)
    let audio = try asset("song.mp3", .audio)
    let connector = LinkedInPublishingConnector()
    func validates(_ assets: [MediaAssetSnapshot], selected: [UUID]? = nil) -> Bool {
      post.mediaAssetIDs = selected ?? assets.map(\.id)
      return !connector.validate(composition: PlatformCompositionSnapshot(post), mediaAssets: assets, account: account)
        .contains { $0.severity == .blocker }
    }
    precondition(validates([]) && validates([one]) && validates([two, one]) && validates([video]) && validates([render]))
    let ordered = try PostServer.orderedMedia([one.id, two.id], from: [two, one])
    precondition(ordered.map(\.id) == [one.id, two.id])
    precondition(!validates([], selected: [one.id]))
    let many = try (0..<21).map { try asset("photo-\($0).png", .image, Data([1])) }
    for invalid in [[one, video], [render, video], [audio], [missing], many] {
      precondition(!validates(invalid))
    }
    post.caption = ""
    precondition(validates([one]) && !validates([]))
    print("PASS: LinkedIn client selection, ordering and validation before server submission")
  }
}
