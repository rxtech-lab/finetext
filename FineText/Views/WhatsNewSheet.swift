import SwiftUI

/// Pages through feature cards. Matches the welcome tour's layout and artwork.
struct WhatsNewSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let features: [WhatsNewFeature]
  @State private var index = 0

  private var lastPage: Bool { index >= features.count - 1 }
  private let accent = Color(red: 0.12, green: 0.35, blue: 0.46)

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
          .accessibilityHidden(true)
        Text(LocalizableKey.whatsNew.string).font(.title2.bold())
        Spacer()
        Button(LocalizableKey.close.string) { dismiss() }
          .buttonStyle(.plain).foregroundStyle(.secondary)
          .keyboardShortcut(.cancelAction)
      }
      .padding(.bottom, 16)

      if features.indices.contains(index) {
        WhatsNewCard(feature: features[index])
          .id(features[index].id)
          .transition(.opacity)
      }
      Spacer(minLength: 12)

      if features.count > 1 {
        HStack(spacing: 0) {
          ForEach(features.indices, id: \.self) { i in
            Button { show(i) } label: {
              Capsule()
                .fill(i == index ? Color.primary : Color.secondary.opacity(0.3))
                .frame(width: i == index ? 24 : 7, height: 7)
                .frame(width: 34, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(features[i].title.string)
            .accessibilityAddTraits(i == index ? .isSelected : [])
          }
        }
      }

      HStack(spacing: 12) {
        if index > 0 {
          Button(LocalizableKey.back.string) { show(index - 1) }
            .buttonStyle(.bordered).controlSize(.large)
        }
        Button {
          if lastPage { dismiss() } else { show(index + 1) }
        } label: {
          Text((lastPage ? LocalizableKey.whatsNewDone : .welcomeNext).string)
            .font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(accent, in: Capsule())
        }
        .buttonStyle(.plain).keyboardShortcut(.defaultAction)
      }
      .frame(width: 360)
    }
    .padding(24)
    .frame(width: 560, height: 680)
    .onChange(of: index, initial: true) {
      guard features.indices.contains(index) else { return }
      WhatsNewFeature.markSeen([features[index]], in: DefaultsKey.store)
    }
    // Closing early dismisses the whole batch, including cards that weren't opened.
    .onDisappear { WhatsNewFeature.markSeen(features, in: DefaultsKey.store) }
  }

  private func show(_ page: Int) {
    withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { index = page }
  }
}

private struct WhatsNewCard: View {
  let feature: WhatsNewFeature

  var body: some View {
    VStack(spacing: 0) {
      Color(red: 0.89, green: 0.94, blue: 0.95)
        .frame(height: 200)
        .overlay { Self.image("background").resizable().scaledToFill() }
        .overlay { illustration }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityHidden(true)

      Text(feature.title.string)
        .font(.system(size: 26, weight: .bold, design: .rounded))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
        .padding(.top, 20)
      Text(feature.detail.string)
        .font(.system(size: 15)).foregroundStyle(.secondary)
        .lineSpacing(3).multilineTextAlignment(.center)
        .frame(maxWidth: 440).fixedSize(horizontal: false, vertical: true)
        .padding(.top, 8)

      VStack(alignment: .leading, spacing: 12) {
        ForEach(feature.highlights, id: \.text) { highlight in
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: highlight.symbol)
              .foregroundStyle(.tint)
              .frame(width: 22)
              .accessibilityHidden(true)
            Text(highlight.text.string).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
      .padding(.top, 18)
    }
  }

  private var illustration: some View {
    RoundedRectangle(cornerRadius: 18)
      .fill(Color(red: 1, green: 0.996, blue: 0.97))
      .frame(width: 180, height: 132)
      .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
      .overlay { Self.image(feature.art).resizable().scaledToFit().padding(20) }
      .overlay(alignment: .topTrailing) {
        Self.image(feature.badge).resizable().scaledToFit()
          .frame(width: 34, height: 34)
          .padding(7)
          .background(Color(red: 1, green: 0.996, blue: 0.97), in: Circle())
          .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
          .offset(x: 20, y: -16)
      }
  }

  private static func image(_ name: String) -> Image {
    let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Welcome/public")
    return Image(nsImage: url.flatMap(NSImage.init(contentsOf:)) ?? NSImage())
  }
}
