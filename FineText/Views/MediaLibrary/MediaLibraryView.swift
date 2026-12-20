import AppKit
import AVKit
import SwiftUI

/// Browse generated and imported images, videos, narration, music, and rendered exports,
/// with local managed-copy health and a lightweight Compose Video sheet backed by Film Studio / AVFoundation.
struct MediaLibraryView: View {
  @Environment(StudioController.self) private var studio
  @State private var filterKind: MediaAssetKind? = nil
  @State private var selectedAssetID: UUID?
  @State private var showComposeVideoSheet = false
  @State private var pendingDeleteAsset: MediaAsset?

  private var filteredAssets: [MediaAsset] {
    guard let filterKind else { return studio.mediaAssets }
    return studio.mediaAssets.filter { $0.kind == filterKind }
  }

  private var selectedAsset: MediaAsset? {
    if let id = selectedAssetID { return filteredAssets.first { $0.id == id } }
    return filteredAssets.first
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Picker("Filter", selection: $filterKind) {
          Text("All Media").tag(Optional<MediaAssetKind>.none)
          ForEach(MediaAssetKind.allCases) { kind in
            Label(kind.displayName, systemImage: kind.symbolName).tag(Optional(kind))
          }
        }
        .frame(width: 180)

        Spacer()

        Button {
          showComposeVideoSheet = true
        } label: {
          Label("Compose Video", systemImage: "film.stack")
        }
        .buttonStyle(.bordered)

        Button {
          studio.importMediaFile()
        } label: {
          Label("Import Media", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 10)
      .background(.bar)

      Divider()

      HSplitView {
        if filteredAssets.isEmpty {
          ContentUnavailableView(
            "No Media Assets Yet",
            systemImage: "photo.on.rectangle.angled",
            description: Text("Generate visuals via a workflow or import images, video clips, narration, and background music.")
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 220), spacing: 14)], spacing: 14) {
              ForEach(filteredAssets) { asset in
                mediaCard(asset)
              }
            }
            .padding(18)
          }
          .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }

        inspectorPane
          .frame(minWidth: 260, idealWidth: 300, maxWidth: 360, maxHeight: .infinity)
      }
    }
    .sheet(isPresented: $showComposeVideoSheet) {
      ComposeVideoSheet(assets: studio.mediaAssets) { renderedAsset in
        studio.context.insert(renderedAsset)
        try? studio.context.save()
        studio.reloadAll()
        selectedAssetID = renderedAsset.id
        studio.showOverlay("Rendered video saved to Media Library", symbol: "film.stack")
      }
    }
    .confirmationDialog(
      "Remove media asset?",
      isPresented: Binding(
        get: { pendingDeleteAsset != nil },
        set: { if !$0 { pendingDeleteAsset = nil } }
      ),
      titleVisibility: .visible
    ) {
      Button("Delete", role: .destructive) {
        if let asset = pendingDeleteAsset {
          try? FileManager.default.removeItem(at: asset.localURL())
          studio.context.delete(asset)
          try? studio.context.save()
          studio.reloadAll()
          studio.showOverlay("Media removed from library", symbol: "trash")
        }
        pendingDeleteAsset = nil
      }
    }
  }

  private func mediaCard(_ asset: MediaAsset) -> some View {
    let selected = selectedAsset?.id == asset.id
    let reuseCount = studio.compositions.filter { $0.mediaAssetIDs.contains(asset.id) }.count

    return VStack(alignment: .leading, spacing: 8) {
      ZStack {
        RoundedRectangle(cornerRadius: 8)
          .fill(Color.secondary.opacity(0.12))
          .frame(height: 112)
        if asset.kind == .image, let img = NSImage(contentsOf: asset.localURL()) {
          Image(nsImage: img)
            .resizable()
            .scaledToFill()
            .frame(height: 112)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
          VStack(spacing: 6) {
            Image(systemName: asset.kind.symbolName)
              .font(.title2)
              .foregroundStyle(Color.accentColor)
            if let dur = asset.durationSeconds {
              Text(String(format: "%.1fs", dur))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
        }
      }

      Text(asset.title)
        .font(.callout.weight(.medium))
        .lineLimit(1)

      HStack {
        Text(asset.kind.displayName)
          .font(.caption2)
          .foregroundStyle(.secondary)
        Spacer()
        if reuseCount > 0 {
          Text("\(reuseCount) post\(reuseCount == 1 ? "" : "s")")
            .font(.caption2)
            .foregroundStyle(Color.accentColor)
        }
      }
    }
    .padding(10)
    .background(selected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: selected ? 1.5 : 0.75))
    .contentShape(Rectangle())
    .onTapGesture { selectedAssetID = asset.id }
    .contextMenu {
      Button {
        studio.copyMediaAsset(asset)
      } label: {
        Label(asset.kind.copyActionTitle, systemImage: "doc.on.doc")
      }
      if asset.kind == .image {
        Button {
          studio.copyMediaFile(asset)
        } label: {
          Label("Copy File", systemImage: "doc.on.clipboard")
        }
      }
      Divider()
      Button {
        NSWorkspace.shared.activateFileViewerSelecting([asset.localURL()])
      } label: {
        Label("Reveal in Finder", systemImage: "folder")
      }
      Divider()
      Button(role: .destructive) {
        pendingDeleteAsset = asset
      } label: {
        Label("Delete", systemImage: "trash")
      }
    }
  }

  private var inspectorPane: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Text("ASSET DETAILS")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)

        if let asset = selectedAsset {
          ZStack {
            RoundedRectangle(cornerRadius: 10)
              .fill(Color.secondary.opacity(0.12))
              .frame(height: 150)
            if asset.kind == .image, let img = NSImage(contentsOf: asset.localURL()) {
              Image(nsImage: img)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 150)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
              VStack(spacing: 6) {
                Image(systemName: asset.kind.symbolName)
                  .font(.largeTitle)
                  .foregroundStyle(Color.accentColor)
                if let dur = asset.durationSeconds {
                  Text(String(format: "%.1fs", dur))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
              }
            }
          }
          .frame(maxWidth: .infinity)
          .contentShape(RoundedRectangle(cornerRadius: 10))
          .contextMenu {
            Button {
              studio.copyMediaAsset(asset)
            } label: {
              Label(asset.kind.copyActionTitle, systemImage: "doc.on.doc")
            }
            if asset.kind == .image {
              Button {
                studio.copyMediaFile(asset)
              } label: {
                Label("Copy File", systemImage: "doc.on.clipboard")
              }
            }
            Divider()
            Button {
              NSWorkspace.shared.activateFileViewerSelecting([asset.localURL()])
            } label: {
              Label("Reveal in Finder", systemImage: "folder")
            }
          }

          Text(asset.title).font(.headline)

          LabeledContent("Kind", value: asset.kind.displayName)
          LabeledContent("Source", value: asset.source.displayName)
          LabeledContent("Managed Copy", value: asset.fileExists() ? "Available locally" : "Missing file")
          LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: asset.fileSizeBytes, countStyle: .file))
          if let filmID = asset.filmStudioDocumentID {
            LabeledContent("Film Studio Doc", value: filmID)
          }

          Divider()

          HStack {
            Button {
              studio.copyMediaAsset(asset)
            } label: {
              Label("Copy", systemImage: "doc.on.doc")
            }
            .buttonStyle(.borderedProminent)
            Button("Reveal in Finder") {
              NSWorkspace.shared.activateFileViewerSelecting([asset.localURL()])
            }
            .buttonStyle(.bordered)
            Spacer()
            Button(role: .destructive) {
              pendingDeleteAsset = asset
            } label: {
              Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
          }
        } else {
          Text("Select a media asset to inspect its managed local copy, reuse count, or Film Studio link.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      }
      .padding(18)
    }
    .background(.background.secondary.opacity(0.45))
  }
}

/// Lightweight Compose Video sheet (Section 2 Step 5 mockup): arranges video, narration, and music tracks,
/// previews/renders via Film Studio or native AVFoundation, and returns the rendered export to Media Library.
struct ComposeVideoSheet: View {
  @Environment(\.dismiss) private var dismiss
  let assets: [MediaAsset]
  let onRendered: (MediaAsset) -> Void

  @State private var selectedVideoID: UUID?
  @State private var selectedNarrationID: UUID?
  @State private var selectedMusicID: UUID?
  @State private var narrationVolume: Double = 1.0
  @State private var musicVolume: Double = 0.2
  @State private var trimEndSeconds: Double = 10.0
  @State private var isRendering = false
  @State private var renderError: String?

  private var videos: [MediaAsset] { assets.filter { $0.kind.isVideoCompatible } }
  private var narrations: [MediaAsset] { assets.filter { $0.kind == .narration || $0.kind == .audio } }
  private var musicTracks: [MediaAsset] { assets.filter { $0.kind == .music || $0.kind == .audio } }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Compose Video")
          .font(.headline)
        Spacer()
        Text("YouTube · 16:9")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .padding(18)

      Divider()

      VStack(alignment: .leading, spacing: 18) {
        // Preview box
        let selectedVideo = videos.first(where: { $0.id == selectedVideoID })
        ZStack {
          RoundedRectangle(cornerRadius: 12)
            .fill(Color.black.opacity(0.88))
            .frame(height: 170)
          VStack(spacing: 8) {
            Image(systemName: "play.rectangle.fill")
              .font(.system(size: 36))
              .foregroundStyle(.white.opacity(0.85))
            Text(selectedVideo?.title ?? "Select a video clip below")
              .font(.callout)
              .foregroundStyle(.white.opacity(0.85))
          }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .contextMenu {
          if let selectedVideo {
            Button {
              _ = MediaClipboard.copyAsset(selectedVideo)
            } label: {
              Label(selectedVideo.kind.copyActionTitle, systemImage: "doc.on.doc")
            }
            Button {
              NSWorkspace.shared.activateFileViewerSelecting([selectedVideo.localURL()])
            } label: {
              Label("Reveal in Finder", systemImage: "folder")
            }
          }
        }

        // Timeline tracks
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text("Video").frame(width: 76, alignment: .leading).font(.callout.weight(.medium))
            Picker("Video Track", selection: $selectedVideoID) {
              Text("None").tag(Optional<UUID>.none)
              ForEach(videos) { v in Text(v.title).tag(Optional(v.id)) }
            }
            .labelsHidden()
          }

          HStack {
            Text("Narration").frame(width: 76, alignment: .leading).font(.callout.weight(.medium))
            Picker("Narration Track", selection: $selectedNarrationID) {
              Text("None").tag(Optional<UUID>.none)
              ForEach(narrations) { a in Text(a.title).tag(Optional(a.id)) }
            }
            .labelsHidden()
            Slider(value: $narrationVolume, in: 0...1).frame(width: 110)
            Text("\(Int(narrationVolume * 100))%").font(.caption.monospacedDigit()).frame(width: 36)
          }

          HStack {
            Text("Music").frame(width: 76, alignment: .leading).font(.callout.weight(.medium))
            Picker("Music Track", selection: $selectedMusicID) {
              Text("None").tag(Optional<UUID>.none)
              ForEach(musicTracks) { m in Text(m.title).tag(Optional(m.id)) }
            }
            .labelsHidden()
            Slider(value: $musicVolume, in: 0...1).frame(width: 110)
            Text("\(Int(musicVolume * 100))%").font(.caption.monospacedDigit()).frame(width: 36)
          }

          HStack {
            Text("Trim").frame(width: 76, alignment: .leading).font(.callout.weight(.medium))
            Slider(value: $trimEndSeconds, in: 3...60, step: 1)
            Text("\(Int(trimEndSeconds))s").font(.caption.monospacedDigit()).frame(width: 36)
          }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))

        if let renderError {
          Text(renderError)
            .font(.caption)
            .foregroundStyle(.red)
        }

        Spacer()
      }
      .padding(18)

      Divider()

      HStack {
        Button("Open in Film Studio") {
          NSWorkspace.shared.open(FilmStudioClient.downloadURL)
        }
        .buttonStyle(.bordered)

        Spacer()

        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)

        Button {
          Task { await renderExport() }
        } label: {
          if isRendering {
            ProgressView().controlSize(.small)
          } else {
            Text("Render and Attach")
          }
        }
        .buttonStyle(.borderedProminent)
        .disabled(selectedVideoID == nil || isRendering)
      }
      .padding(16)
    }
    .frame(minWidth: 560, minHeight: 500)
    .onAppear {
      selectedVideoID = videos.first?.id
      selectedNarrationID = narrations.first?.id
      selectedMusicID = musicTracks.first?.id
    }
  }

  private func renderExport() async {
    guard let video = videos.first(where: { $0.id == selectedVideoID }) else { return }
    isRendering = true
    renderError = nil
    defer { isRendering = false }

    let narration = narrations.first(where: { $0.id == selectedNarrationID })
    let music = musicTracks.first(where: { $0.id == selectedMusicID })
    let filename = "\(UUID().uuidString.prefix(8))-Rendered-Export.mov"
    let outputURL = ManagedMediaStore.defaultDirectory.appending(path: filename)

    do {
      try FileManager.default.createDirectory(at: ManagedMediaStore.defaultDirectory, withIntermediateDirectories: true)
      _ = try await FilmStudioClient.composeLocalVideo(
        videoURL: video.localURL(),
        narrationURL: narration?.localURL(),
        musicURL: music?.localURL(),
        narrationVolume: Float(narrationVolume),
        musicVolume: Float(musicVolume),
        trimEndSeconds: trimEndSeconds,
        outputURL: outputURL
      )
      let attrs = try FileManager.default.attributesOfItem(atPath: outputURL.path)
      let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
      let rendered = MediaAsset(
        draftID: video.draftID,
        runID: video.runID,
        kind: .renderedVideo,
        title: "Rendered · \(video.title)",
        relativeFilePath: filename,
        mimeType: "video/quicktime",
        source: .rendered,
        durationSeconds: trimEndSeconds,
        fileSizeBytes: size
      )
      onRendered(rendered)
      dismiss()
    } catch {
      renderError = error.localizedDescription
    }
  }
}
