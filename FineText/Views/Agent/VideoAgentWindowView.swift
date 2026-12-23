import SwiftUI

/// One window for a video step, from its first draft to its last change:
/// the live preview and timeline on the left, the agent on the right.
struct VideoAgentWindowView: View {
  @Environment(StudioController.self) private var studio
  let chats: VideoAgentChats
  let target: VideoRefinementTarget?
  @State private var loading = false

  private struct Version: Equatable {
    let creating: Bool
    let asset: UUID?
  }

  var body: some View {
    if let target, let video = chats.chat(for: target).video, let step = video.step {
      let creating = AgentActivity.shared.isLive(target.activityKey)
      HSplitView {
        picture(video, creating: creating)
          .frame(minWidth: 420, idealWidth: 720, maxWidth: .infinity, maxHeight: .infinity)
        AgentWindowView(chat: chats.chat(for: target))
          .frame(minWidth: 440, idealWidth: 460, maxWidth: 520, maxHeight: .infinity)
      }
      .navigationTitle(step.displayLabel)
      .toolbar {
        FilmStudioInstallButton()
        if let film = video.asset?.filmStudioDocumentID {
          Button("Show Project in Finder", systemImage: "folder") {
            studio.revealFilmStudioProject(film)
          }
          .labelStyle(.titleAndIcon)
          .help("Reveal the saved Film Studio project")
        }
      }
      .task(id: Version(creating: creating, asset: video.asset?.id)) {
        guard !creating, video.asset != nil else { return }
        loading = true
        defer { loading = false }
        await video.loadPreview()
      }
    } else {
      ContentUnavailableView("Video Unavailable", systemImage: "film",
        description: Text("Run the video step again, then open its Agent Chat."))
        .frame(minWidth: 480, minHeight: 320)
    }
  }

  @ViewBuilder private func picture(_ video: VideoRefinement, creating: Bool) -> some View {
    let draft = AgentActivity.shared.previews[video.target.activityKey]
    if let film = creating ? draft : video.preview ?? draft {
      FilmPreviewView(film: film)
        .overlay(alignment: .topLeading) {
          if let note = note(video, creating: creating) {
            Text(note)
              .font(.caption.weight(.medium))
              .padding(.horizontal, 10)
              .padding(.vertical, 5)
              .background(.regularMaterial, in: .capsule)
              .padding(12)
          }
        }
    } else if loading {
      ProgressView("Loading preview…")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let asset = video.asset, !creating {
      // Film Studio can't open the project, so play the finished file.
      VideoPlayback(url: asset.localURL())
        .aspectRatio(CGFloat(asset.width ?? 16) / CGFloat(max(1, asset.height ?? 9)), contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    } else {
      ContentUnavailableView(creating ? "Preparing Your Video" : "No Preview", systemImage: "film",
        description: Text(creating ? "Sound and animation appear here as the agent makes them."
                                   : "Run this step to create its video."))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func note(_ video: VideoRefinement, creating: Bool) -> LocalizedStringKey? {
    if creating { return "Live draft" }
    if video.rendering { return "Rendering your changes…" }
    return video.hasUnrenderedChanges ? "Changes not rendered yet" : nil
  }
}
