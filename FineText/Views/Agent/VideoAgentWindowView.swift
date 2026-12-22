import SwiftUI

/// Watch a video and refine it with an agent in the same window.
struct VideoAgentWindowView: View {
  @Environment(StudioController.self) private var studio
  let chats: VideoAgentChats
  let target: VideoRefinementTarget?

  var body: some View {
    if let target, let video = chats.chat(for: target).video, let asset = video.asset {
      HSplitView {
        preview(asset, video: video)
          .frame(minWidth: 380, idealWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
        AgentWindowView(chat: chats.chat(for: target))
          .frame(minWidth: 440, idealWidth: 480, maxWidth: 640, maxHeight: .infinity)
      }
      .navigationTitle("Refine \(video.step?.title ?? "Video")")
      .toolbar {
        FilmStudioInstallButton()
        if let film = asset.filmStudioDocumentID {
          Button("Show Project in Finder", systemImage: "folder") {
            studio.revealFilmStudioProject(film)
          }
          .labelStyle(.titleAndIcon)
          .help("Reveal the saved Film Studio project")
        }
      }
    } else {
      ContentUnavailableView("Video Unavailable", systemImage: "film",
        description: Text("Run the video step again, then choose Refine with Agent."))
        .frame(minWidth: 480, minHeight: 320)
    }
  }

  private func preview(_ asset: MediaAsset, video: VideoRefinement) -> some View {
    VStack(spacing: 14) {
      VideoPlayback(url: asset.localURL())
        .aspectRatio(CGFloat(asset.width ?? 16) / CGFloat(max(1, asset.height ?? 9)), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      Text(video.rendering ? "Rendering your changes…" : details(asset))
        .font(.callout.monospacedDigit())
        .foregroundStyle(.secondary)
    }
    .padding(20)
    .background(.background.secondary)
  }

  private func details(_ asset: MediaAsset) -> String {
    var parts = [String]()
    if let seconds = asset.durationSeconds { parts.append(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))) }
    if let width = asset.width, let height = asset.height { parts.append("\(width) × \(height)") }
    return parts.joined(separator: " · ")
  }
}
