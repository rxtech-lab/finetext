import AppKit
import AVKit
import SwiftUI

/// Browse generated and imported images, videos, narration, music, and rendered exports,
/// with local managed-copy health and a lightweight Compose Video sheet backed by Film Studio / AVFoundation.
struct MediaLibraryView: View {
  @Environment(StudioController.self) private var studio
  @State private var filterKind: MediaAssetKind? = nil
  @State private var selectedAssetID: UUID?
  @State private var previewAsset: MediaAsset?
  @State private var showComposeVideoSheet = false
  @State private var pendingDeleteAsset: MediaAsset?

  private var filteredAssets: [MediaAsset] {
    guard let filterKind else { return studio.libraryAssets }
    return studio.libraryAssets.filter { $0.kind == filterKind }
  }

  private var selectedAsset: MediaAsset? {
    if let id = selectedAssetID, let asset = filteredAssets.first(where: { $0.id == id }) { return asset }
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
            studio.mediaDraft == nil ? "No Media Assets Yet" : "No Matching Media for This Draft",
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
    .sheet(item: $previewAsset) { asset in
      VideoPreviewSheet(title: asset.title, url: asset.localURL())
    }
    .sheet(isPresented: $showComposeVideoSheet) {
      ComposeVideoSheet(assets: studio.libraryAssets) { renderedAsset in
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
          try? FileManager.default.removeItem(at: asset.captionURL())
          try? FileManager.default.removeItem(at: asset.trackURL())
          try? FileManager.default.removeItem(at: asset.localURL())
          studio.context.delete(asset)
          try? studio.context.save()
          studio.reloadAll()
          studio.showOverlay("Media removed from library", symbol: "trash")
        }
        pendingDeleteAsset = nil
      }
    } message: {
      if let asset = pendingDeleteAsset, asset.kind.isVideoCompatible,
         studio.drafts.contains(where: { $0.originalText.contains(DraftVideoReference.marker(asset.id)) }) {
        Text("This video is used in a draft. Deleting its library file will make those video blocks unavailable.")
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
        if asset.kind.isVideoCompatible {
          VideoThumbnail(asset: asset, style: .grid) {
            selectedAssetID = asset.id
            previewAsset = asset
          }
          .frame(height: 112)
          .clipShape(RoundedRectangle(cornerRadius: 8))
        } else if asset.kind == .image, let img = NSImage(contentsOf: asset.localURL()) {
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
            if asset.kind.isVideoCompatible {
              VideoThumbnail(asset: asset, style: .inspector) {
                previewAsset = asset
              }
              .frame(height: 150)
              .clipShape(RoundedRectangle(cornerRadius: 10))
            } else if asset.kind == .image, let img = NSImage(contentsOf: asset.localURL()) {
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

          if asset.kind.isVideoCompatible && FileManager.default.fileExists(atPath: asset.captionURL().path) {
            Button("Reveal SRT Captions", systemImage: "captions.bubble") {
              NSWorkspace.shared.activateFileViewerSelecting([asset.captionURL()])
            }
          }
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

struct VideoThumbnail: View {
  enum Style { case grid, inspector, step, composer, compact }

  let asset: MediaAsset
  let style: Style
  let preview: () -> Void

  @State private var poster: MediaVideoPoster?

  var body: some View {
    let url = asset.localURL()
    if asset.fileExists() {
      let size: CGFloat = style == .inspector ? 44 : (style == .compact ? 24 : 34)
      let fullTile = style == .step || style == .composer || style == .compact
      ZStack {
        Color.black.overlay {
          if let poster {
            Image(decorative: poster.image, scale: 1)
              .resizable()
              .aspectRatio(contentMode: style == .grid || style == .compact ? .fill : .fit)
          }
        }
        Button(action: preview) {
          Image(systemName: "play.fill")
            .font(style == .inspector ? .title2 : (style == .compact ? .caption : .body))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(.black.opacity(0.7), in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.75)))
            .padding(8)
            .frame(maxWidth: fullTile ? .infinity : nil, maxHeight: fullTile ? .infinity : nil,
                   alignment: style == .step ? .bottomLeading : .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Preview \(asset.title)")
        .help("Preview Video")
      }
      .overlay(alignment: .bottomTrailing) {
        if style != .compact, let seconds = poster?.duration ?? asset.durationSeconds, seconds.isFinite, seconds > 0 {
          Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
            .padding(8)
            .allowsHitTesting(false)
        }
      }
      .task(id: url) {
        poster = nil
        let frame = await MediaVideoPoster.load(url)
        if !Task.isCancelled { poster = frame }
      }
    } else {
      Label("Missing file", systemImage: "film")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }
}

struct VideoPreviewSheet: View {
  @Environment(\.dismiss) private var dismiss
  let title: String
  let url: URL

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(title).font(.headline).lineLimit(1)
        Spacer()
        Button("Done") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding()
      if let motion = LiveMotion(contentsOf: url) {
        FilmPreviewView(film: motion.film).frame(minHeight: 400)
      } else {
        VideoPlayback(url: url)
      }
    }
    .frame(minWidth: 540, idealWidth: 800, maxWidth: .infinity,
           minHeight: 360, idealHeight: 506, maxHeight: .infinity)
  }
}

/// Insert only after a play request so browsing outputs never starts audio.
struct VideoPlayback: View {
  let url: URL
  @State private var player = AVPlayer()
  @State private var failed = false

  var body: some View {
    ZStack {
      if failed {
        VStack(spacing: 6) {
          Label("Video unavailable", systemImage: "film").font(.headline)
          Text("Check that the local file exists and uses a supported video format.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        VideoPreviewPlayer(player: player)
      }
    }
    .onChange(of: url, initial: true) {
      failed = false
      player.replaceCurrentItem(with: AVPlayerItem(url: url))
      player.play()
    }
    .onReceive(player.publisher(for: \.currentItem?.status)) { status in
      failed = status == .failed
    }
    .onDisappear {
      player.pause()
      player.replaceCurrentItem(with: nil)
    }
  }
}

/// Reference AVKit directly so the macOS player class is linked even in builds that strip unused frameworks.
private struct VideoPreviewPlayer: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = .inline
    view.showsFullScreenToggleButton = true
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {
    if view.player !== player { view.player = player }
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
  @State private var settings = FilmRenderSettings()
  @State private var script = ""
  @State private var isRendering = false
  @State private var renderError: String?
  /// Recordings that belong to a longer track, loaded once from disk.
  @State private var tracks: [UUID: [FilmTrackPart]] = [:]

  private var videos: [MediaAsset] { assets.filter { $0.kind.isVideoCompatible && !$0.isLiveMotion } }
  private var narrations: [MediaAsset] { choices(.narration) }
  private var musicTracks: [MediaAsset] { choices(.music) }

  /// List a track once, however many recordings it has.
  private func choices(_ kind: MediaAssetKind) -> [MediaAsset] {
    var seen = Set<[FilmTrackPart]>()
    return assets.filter { asset in
      guard asset.kind == kind || asset.kind == .audio else { return false }
      guard let parts = tracks[asset.id] else { return true }
      return seen.insert(parts).inserted
    }
  }

  private func label(_ asset: MediaAsset) -> String {
    guard let parts = tracks[asset.id], parts.count > 1 else { return asset.title }
    return "\(asset.title) (full track, \(parts.count) parts)"
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Compose Video")
          .font(.headline)
        Spacer()
        Text("QuickTime movie")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .padding(18)

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          // Preview box
          let selectedVideo = videos.first(where: { $0.id == selectedVideoID })
          ZStack {
            RoundedRectangle(cornerRadius: 12)
              .fill(Color.black.opacity(0.88))
              .frame(height: 126)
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
                ForEach(narrations) { a in Text(label(a)).tag(Optional(a.id)) }
              }
              .labelsHidden()
              Slider(value: $narrationVolume, in: 0...1).frame(width: 110)
              Text("\(Int(narrationVolume * 100))%").font(.caption.monospacedDigit()).frame(width: 36)
            }

            HStack {
              Text("Music").frame(width: 76, alignment: .leading).font(.callout.weight(.medium))
              Picker("Music Track", selection: $selectedMusicID) {
                Text("None").tag(Optional<UUID>.none)
                ForEach(musicTracks) { m in Text(label(m)).tag(Optional(m.id)) }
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

          GroupBox("Video export") {
            VStack(alignment: .leading, spacing: 10) {
              FilmRenderControls(settings: $settings)
              if settings.exportCaptions == true {
                TextField("Caption script", text: $script, axis: .vertical)
                  .lineLimit(2...4)
                  .textFieldStyle(.roundedBorder)
                Text("Timings are estimated from the script and audio length.")
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
            .padding(8)
          }
        }
        .padding(18)
      }

      Divider()

      HStack {
        FilmStudioInstallButton()

        Spacer()

        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)

        Button {
          Task { await renderExport() }
        } label: {
          Text("Render and Attach")
        }
        .buttonStyle(.borderedProminent)
        .disabled(selectedVideoID == nil || isRendering || (settings.exportCaptions == true && script.trimmed.isEmpty))
      }
      .padding(16)
    }
    .frame(width: 600, height: 690)
    .disabled(isRendering)
    .interactiveDismissDisabled(isRendering)
    .overlay {
      if isRendering {
        ProgressView("Rendering video…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
      }
    }
    .alert("Export failed", isPresented: Binding(get: { renderError != nil }, set: { if !$0 { renderError = nil } })) {
      Button("OK") { renderError = nil }
    } message: { Text(renderError ?? "") }
    .onAppear {
      tracks = Dictionary(uniqueKeysWithValues: assets.compactMap { asset in
        let parts = asset.trackParts(among: assets)
        return parts.isEmpty ? nil : (asset.id, parts)
      })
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
    let voiceParts = narration.flatMap { tracks[$0.id] } ?? []
    let filename = "\(UUID().uuidString)-Rendered-Export.mov"
    let outputURL = ManagedMediaStore.defaultDirectory.appending(path: filename)

    do {
      try FileManager.default.createDirectory(at: ManagedMediaStore.defaultDirectory, withIntermediateDirectories: true)
      _ = try await FilmStudioClient.composeLocalVideo(
        videoURL: video.localURL(),
        narrationURL: narration?.localURL(),
        musicURL: music?.localURL(),
        narrationParts: voiceParts,
        musicParts: music.flatMap { tracks[$0.id] } ?? [],
        narrationVolume: Float(narrationVolume),
        musicVolume: Float(musicVolume),
        trimEndSeconds: trimEndSeconds,
        settings: settings,
        outputURL: outputURL
      )
      let duration = try await AVURLAsset(url: outputURL).load(.duration).seconds
      if settings.exportCaptions == true {
        var length = duration
        if let last = voiceParts.last {
          length = last.start + last.duration
        } else if let narration {
          length = try await AVURLAsset(url: narration.localURL()).load(.duration).seconds
        }
        let srt = try FilmCaptions.srt(script: script, duration: length, trim: duration)
        try srt.write(to: outputURL.deletingPathExtension().appendingPathExtension("srt"),
                      atomically: true, encoding: .utf8)
      }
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
        durationSeconds: duration,
        fileSizeBytes: size
      )
      onRendered(rendered)
      dismiss()
    } catch {
      try? FileManager.default.removeItem(at: outputURL)
      try? FileManager.default.removeItem(at: outputURL.deletingPathExtension().appendingPathExtension("srt"))
      renderError = error.localizedDescription
    }
  }
}
