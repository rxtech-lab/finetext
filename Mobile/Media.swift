import QuickLook
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct MediaLibrary: View {
  @Query(sort: \MediaAsset.createdAt, order: .reverse) private var assets: [MediaAsset]
  @State private var importing = false

  var body: some View {
    List(assets) { asset in
      NavigationLink {
        MediaDetail(asset: asset)
      } label: {
        Label {
          VStack(alignment: .leading) {
            Text(asset.title)
            Text(asset.fileSizeBytes, format: .byteCount(style: .file)).font(.caption).foregroundStyle(.secondary)
          }
        } icon: { Image(systemName: asset.kind.symbolName) }
      }
    }
    .overlay {
      if assets.isEmpty {
        ContentUnavailableView {
          Label("No media yet", systemImage: "photo.on.rectangle.angled")
        } description: { Text("Import images, videos or audio from Files to attach to posts.") }
        actions: { Button("Import Media") { importing = true }.buttonStyle(.borderedProminent) }
      }
    }
    .toolbar { Button("Import Media", systemImage: "plus") { importing = true } }
    .sheet(isPresented: $importing) { ImportMedia() }
  }
}

private struct ImportMedia: View {
  @Environment(\.modelContext) private var context
  @Environment(\.dismiss) private var dismiss
  @Environment(Feedback.self) private var feedback
  @State private var picking = false
  @State private var source: URL?
  @State private var title = ""
  @State private var importing = false

  var body: some View {
    EditorSheet(title: "Import Media", action: "Import", disabled: source == nil || title.trimmed.isEmpty,
                save: { importing = true }) {
      Button(source?.lastPathComponent ?? "Choose File", systemImage: "folder") { picking = true }
      TextField("Media title", text: $title)
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: [.image, .movie, .audio]) { result in
      do {
        source = try result.get()
        title = source?.deletingPathExtension().lastPathComponent ?? ""
      } catch { feedback.show(error.localizedDescription, error: true) }
    }
    .disabled(importing)
    .interactiveDismissDisabled(importing)
    .overlay { if importing { ProgressView("Importing…").padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
    .task(id: importing) {
      guard importing, let source else { return }
      defer { importing = false }
      do {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let type = try source.resourceValues(forKeys: [.contentTypeKey]).contentType ?? .data
        let kind: MediaAssetKind = type.conforms(to: .image) ? .image : type.conforms(to: .audio) ? .audio : .video
        let file = try await Task.detached { try ManagedMediaStore.importFile(from: source) }.value
        let asset = MediaAsset(kind: kind, title: title.trimmed, relativeFilePath: file.relativePath,
                               mimeType: type.preferredMIMEType ?? "application/octet-stream",
                               source: .imported, fileSizeBytes: file.fileSize)
        context.insert(asset)
        if feedback.save(context, "Media imported") { dismiss() }
        else { try? FileManager.default.removeItem(at: ManagedMediaStore.defaultDirectory.appending(path: file.relativePath)) }
      } catch { feedback.show(error.localizedDescription, error: true) }
    }
  }
}

private struct MediaDetail: View {
  @Environment(\.modelContext) private var context
  @Environment(\.dismiss) private var dismiss
  @Environment(Feedback.self) private var feedback
  @Query private var posts: [PlatformComposition]
  @State private var preview: URL?
  @State private var deleting = false
  let asset: MediaAsset

  var body: some View {
    let attached = posts.contains { $0.mediaAssetIDs.contains(asset.id) || $0.thumbnailAssetID == asset.id }
    List {
      LabeledContent("Type", value: asset.kind.displayName)
      LabeledContent("Size") { Text(asset.fileSizeBytes, format: .byteCount(style: .file)) }
      if asset.fileExists() {
        Button("Preview", systemImage: "eye") { preview = asset.localURL() }
        ShareLink(item: asset.localURL())
      } else { Text("File unavailable") }
      if attached { Text("Remove this file from posts before deleting it.").foregroundStyle(.secondary) }
      Button("Delete Media", role: .destructive) { deleting = true }.disabled(attached)
    }
    .navigationTitle(asset.title)
    .quickLookPreview($preview)
    .confirmationDialog("Delete the local copy?", isPresented: $deleting, titleVisibility: .visible) {
      Button("Delete Media", role: .destructive) {
        let files = [asset.localURL(), asset.captionURL(), asset.trackURL()]
        context.delete(asset)
        if feedback.save(context, "Media deleted") {
          for file in files { try? FileManager.default.removeItem(at: file) }
          dismiss()
        }
      }
    }
  }
}
