import MotionSwiftUI
import SwiftUI

struct WelcomeSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var phase
  @State private var index = 0
  @State private var player = MotionPlayer(
    configuration: .init(scale: 1, cacheBytes: 12 << 20, retainsModules: true))
  @State private var unavailable = false

  private let pages: [(id: String, title: LocalizableKey, detail: LocalizableKey, symbol: String)] = [
    ("Draft", .welcomeDraft, .welcomeDraftDetail, "square.and.pencil"),
    ("Flow", .welcomeFlow, .welcomeFlowDetail, "point.3.connected.trianglepath.dotted"),
    ("Review", .welcomeReview, .welcomeReviewDetail, "paperplane"),
    ("Insights", .welcomeInsights, .welcomeInsightsDetail, "chart.xyaxis.line")
  ]
  private var lastPage: Bool { index == pages.count - 1 }
  private let accent = Color(red: 0.12, green: 0.35, blue: 0.46)

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
          .accessibilityHidden(true)
        Text("FineText").font(.title2.bold())
        Spacer()
        Button(LocalizableKey.welcomeSkip.string) { dismiss() }
          .buttonStyle(.plain).foregroundStyle(.secondary)
          .keyboardShortcut(.cancelAction)
      }
      .padding(.bottom, 16)

      Color(red: 0.89, green: 0.94, blue: 0.95)
        .aspectRatio(16.0 / 9, contentMode: .fit)
        .overlay {
          if unavailable || player.renderError != nil {
            Image(systemName: pages[index].symbol).font(.system(size: 64)).foregroundStyle(accent)
          } else {
            WelcomeFrame(player: player)
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityHidden(true)

      HStack(spacing: 0) {
        ForEach(pages.indices, id: \.self) { i in
          Button {
            index = i
          } label: {
            Capsule()
              .fill(i == index ? Color.primary : Color.secondary.opacity(0.3))
              .frame(width: i == index ? 24 : 7, height: 7)
              .frame(width: 34, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(pages[i].title.string)
          .accessibilityAddTraits(i == index ? .isSelected : [])
        }
      }
      Text(pages[index].title.string)
        .font(.system(size: 28, weight: .bold, design: .rounded))
        .accessibilityAddTraits(.isHeader)
      Text(pages[index].detail.string)
        .font(.system(size: 15)).foregroundStyle(.secondary)
        .lineSpacing(3).multilineTextAlignment(.center)
        .frame(maxWidth: 460).fixedSize(horizontal: false, vertical: true)
        .padding(.top, 8)
      Spacer(minLength: 20)

      HStack(spacing: 12) {
        if index > 0 {
          Button(LocalizableKey.back.string) { index -= 1 }
            .buttonStyle(.bordered).controlSize(.large)
        }
        Button {
          if lastPage { dismiss() } else { index += 1 }
        } label: {
          HStack {
            Text((lastPage ? LocalizableKey.welcomeStart : .welcomeNext).string)
            Image(systemName: "arrow.right")
          }
          .font(.headline).foregroundStyle(.white)
          .frame(maxWidth: .infinity, minHeight: 44)
          .background(accent, in: Capsule())
        }
        .buttonStyle(.plain).keyboardShortcut(.defaultAction)
      }
      .frame(width: 360)
    }
    .padding(24)
    .frame(width: 624, height: 632)
    .task {
      guard let project = Bundle.main.url(forResource: "Welcome", withExtension: nil) else {
        unavailable = true
        return
      }
      player.loops = false
      await player.load(.portable(project: project, entry: "src/index.tsx"), compositionID: pages[index].id)
      guard !Task.isCancelled else { return }
      showPage()
    }
    .onChange(of: index) { showPage() }
    .onChange(of: reduceMotion) { showPage() }
    .onChange(of: phase) { syncPlayback() }
    .onDisappear { player.pause() }
  }

  private func showPage() {
    player.pause()
    if player.status == .loading { return }
    let id = pages[index].id
    guard let scene = player.compositions.first(where: { $0.id == id }) else {
      unavailable = true
      return
    }
    unavailable = false
    if player.composition?.id != id { player.select(compositionID: id) }
    player.seek(to: reduceMotion ? scene.durationInFrames - 1 : 0)
    syncPlayback()
  }

  private func syncPlayback() {
    guard let scene = player.composition else { return }
    if phase == .active && !reduceMotion && !unavailable && player.currentFrame < scene.durationInFrames - 1 {
      player.play()
    } else {
      player.pause()
    }
  }
}

// Observe frame changes here so playback doesn't invalidate the sheet layout.
private struct WelcomeFrame: View {
  let player: MotionPlayer

  var body: some View {
    if let frame = player.displayedFrame {
      Image(decorative: frame.image, scale: 1).resizable()
    } else {
      ProgressView()
    }
  }
}
