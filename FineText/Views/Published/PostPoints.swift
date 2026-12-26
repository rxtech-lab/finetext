import SwiftUI

struct TopUpButton: View {
  @State private var showing = false

  var body: some View {
    Button("Top Up", systemImage: "plus.circle") { showing = true }
      .labelStyle(.titleAndIcon)
      .help("Top up publishing and analytics points")
      .accessibilityIdentifier("posts.topUp")
      .sensoryFeedback(.selection, trigger: showing)
      .sheet(isPresented: $showing) { PostPointsSheet() }
      #if DEBUG
      .onAppear {
        if FineTextSession.current == .demo && CommandLine.arguments.contains("-FineTextPointsPreview") {
          showing = true
        }
      }
      #endif
  }
}

private struct PostPointsSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @Environment(\.openURL) private var openURL
  @State private var wallet: PostServer.Wallet?
  @State private var busy = false
  @State private var failure: String?
  @State private var selected: PostServer.Pack?
  private let demo = FineTextSession.current != .normal
  private let rates = [
    ("analytics", "Analytics refresh", "chart.bar"),
    ("text", "Text post", "text.alignleft"),
    ("image", "Image post", "photo"),
    ("video", "Video post", "video"),
    ("status", "Status check", "checkmark.circle"),
  ]

  var body: some View {
    NavigationStack {
      Form {
        if let wallet {
          Section {
            HStack(spacing: 14) {
              Image(systemName: "circle.hexagongrid.fill").font(.largeTitle).foregroundStyle(.tint)
              VStack(alignment: .leading, spacing: 3) {
                Text(demo ? "Demo balance" : "Available balance").font(.subheadline).foregroundStyle(.secondary)
                Text("\(wallet.balance.formatted()) points").font(.title2.bold()).monospacedDigit()
              }
              Spacer()
              Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            }.padding(.vertical, 4)
          }
          Section {
            ForEach(wallet.topups) { pack in
              Button { selected = pack } label: {
                HStack {
                  Text("\(pack.amount.formatted()) points").foregroundStyle(.primary)
                  Spacer()
                  Text(price(pack)).fontWeight(.semibold)
                  Image(systemName: "arrow.up.right").font(.caption)
                }.contentShape(Rectangle())
              }.buttonStyle(.borderless).disabled(demo)
            }
            if wallet.topups.isEmpty { Text("No points packs are currently available.").foregroundStyle(.secondary) }
          } header: { Text("Top up") } footer: {
            Text(demo ? "Sample packs only. Purchases are disabled in this demo." : "Checkout opens in your browser. Return here to see your new balance.")
          }
          Section {
            ForEach(rates, id: \.0) { key, title, symbol in
              if let amount = wallet.prices[key] {
                LabeledContent {
                  Text(amount == 0 ? "Free" : amount == 1 ? "1 point" : "\(amount) points").monospacedDigit()
                } label: { Label(title, systemImage: symbol) }
              }
            }
          } header: { Text("Points per post") } footer: {
            Text("Each refresh measures one post. Manual sharing and exports are free.")
          }
        } else if !busy {
          Button("Reload Balance", systemImage: "arrow.clockwise") { Task { await load() } }
        }
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("Publishing & Analytics")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(busy) }
      }
      .disabled(busy)
      .overlay { if busy { ProgressView().padding(22).background(.regularMaterial, in: .rect(cornerRadius: 14)) } }
      .alert("Points unavailable", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        Button("OK", role: .cancel) {}
      } message: { Text(failure ?? "") }
      .confirmationDialog("Continue to checkout?", isPresented: Binding(get: { selected != nil },
        set: { if !$0 { selected = nil } }), titleVisibility: .visible, presenting: selected) { pack in
        Button("Buy \(pack.amount) points for \(price(pack))") { Task { await checkout(pack) } }
        Button("Cancel", role: .cancel) {}
      }
    }
    #if os(macOS)
    .frame(width: 480, height: 610)
    #endif
    .task { await load() }
    .onChange(of: phase) { if phase == .active { Task { await load() } } }
    .sensoryFeedback(.selection, trigger: selected?.id)
    .sensoryFeedback(.error, trigger: failure) { _, new in new != nil }
  }

  private func price(_ pack: PostServer.Pack) -> String {
    (Double(pack.priceAmountCents) / 100).formatted(.currency(code: pack.currency.uppercased()))
  }

  private func load() async {
    guard !busy else { return }
    if demo {
      wallet = .init(balance: 120, prices: ["analytics": 1, "text": 3, "image": 5, "video": 10, "status": 0],
                     topups: [.init(id: "sample", name: "Sample", amount: 100, currency: "USD", priceAmountCents: 199),
                              .init(id: "large", name: "Large", amount: 500, currency: "USD", priceAmountCents: 799)])
      return
    }
    busy = true
    defer { busy = false }
    do { wallet = try await PostServer.wallet() }
    catch { wallet = nil; failure = error.localizedDescription }
  }

  private func checkout(_ pack: PostServer.Pack) async {
    guard !busy, !demo else { return }
    busy = true
    defer { busy = false }
    do {
      let url = try await PostServer.checkout(pack.id)
      if !(await openCheckoutURL(url, using: openURL.callAsFunction)) {
        failure = "Unable to open checkout."
      }
    } catch { failure = error.localizedDescription }
  }
}

// AppKit can deliver SwiftUI's openURL completion on a background queue.
@MainActor
func openCheckoutURL(_ url: URL, using open: (URL, @escaping @Sendable (Bool) -> Void) -> Void) async -> Bool {
  await withCheckedContinuation { continuation in
    open(url) { accepted in continuation.resume(returning: accepted) }
  }
}

struct PublishingRate: View {
  let media: [MediaAsset]
  @State private var rates: [String: Int] = [:]

  var body: some View {
    let kind = media.contains { $0.kind.isVideoCompatible } ? "video" : media.isEmpty ? "text" : "image"
    Text(rates[kind].map { "\($0) points to publish" } ?? "Publishing uses FineText points")
      .font(.caption).foregroundStyle(.secondary)
      .task { rates = (try? await PostServer.prices()) ?? [:] }
  }
}

/// A pull-to-refresh or a dashboard refresh can incur several charges.
@MainActor @Observable final class RefreshConfirmation {
  var prompt: String?
  var failure: String?
  var loading = false
  var action: (() -> Void)?

  func ask(_ posts: [PublishedPost], accounts: [PublishingAccount], perform: @escaping () -> Void) {
    guard !loading else { return }
    let live = Set(accounts.filter { $0.platform != .flowcyBlog && !$0.isSimulated && $0.analyticsPermission.canCollectAnalytics }.map(\.id))
    let count = posts.count { !$0.isTrackingPaused && $0.accountID.map(live.contains) == true }
    guard count > 0 else { return perform() }
    loading = true
    Task {
      defer { loading = false }
      do {
        guard let price = try await PostServer.prices()["analytics"] else { throw URLError(.badServerResponse) }
        let total = price * count
        action = perform
        prompt = "Refresh \(count) post\(count == 1 ? "" : "s") for up to \(total) \(total == 1 ? "point" : "points")?"
      } catch { failure = error.localizedDescription }
    }
  }
}

extension View {
  func confirmRefresh(_ request: RefreshConfirmation, writesReports: Bool) -> some View {
    overlay {
      if request.loading { ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 14)) }
    }
    .confirmationDialog(request.prompt ?? "", isPresented: Binding(get: { request.prompt != nil },
      set: { if !$0 { request.prompt = nil } }), titleVisibility: .visible) {
        Button("Refresh") { request.action?(); request.action = nil }
        Button("Cancel", role: .cancel) { request.action = nil }
    } message: {
      if writesReports { Text("Your report agent updates each refreshed post’s report and the overall report for its draft.") }
    }
    .alert("Couldn’t load prices", isPresented: Binding(get: { request.failure != nil },
      set: { if !$0 { request.failure = nil } })) { Button("OK") {} } message: { Text(request.failure ?? "") }
  }
}
