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
      openURL(url) { opened in if !opened { failure = "Unable to open checkout." } }
    } catch { failure = error.localizedDescription }
  }
}

struct ServerTrackingButton: View {
  let post: PublishedPost
  let account: PublishingAccount
  @State private var showing = false

  var body: some View {
    if !account.isSimulated && account.analyticsPermission.canCollectAnalytics && post.canPauseTracking {
      Button("Server Tracking", systemImage: "clock.arrow.circlepath") { showing = true }
        .sensoryFeedback(.selection, trigger: showing)
        .sheet(isPresented: $showing) { TrackingSheet(post: post, account: account) }
        .task(id: post.id) { _ = try? await PerformanceTrackingService.sync(post) }
    }
  }
}

private struct TrackingSheet: View {
  let post: PublishedPost
  let account: PublishingAccount
  @Environment(\.dismiss) private var dismiss
  @State private var history: PostServer.History?
  @State private var price: Int?
  @State private var busy = false
  @State private var failure: String?
  @State private var count = 4
  @State private var confirming = false

  var body: some View {
    NavigationStack {
      Form {
        Section("Post") {
          Text(post.title).lineLimit(2)
          LabeledContent(account.platform.displayName, value: account.handle)
        }
        if let history, history.remaining > 0 {
          Section("Scheduled refreshes") {
            LabeledContent("Remaining", value: String(history.remaining))
            if let expiry = history.expiresAt {
              LabeledContent("Ends by", value: Date(timeIntervalSince1970: expiry).formatted())
            }
            Button("Stop Schedule", role: .destructive) { Task { await update(stop: true) } }
          }
        } else if let price, history != nil {
          Section {
            Stepper("Up to \(count) refreshes", value: $count, in: 1...12)
            LabeledContent("Maximum cost", value: "\(count * price) points")
            Button("Schedule Refreshes") { confirming = true }
              .disabled(post.isTrackingPaused || account.isBudgetExhausted)
          } header: { Text("Every six hours") } footer: {
            Text(post.isTrackingPaused ? "Resume tracking before scheduling." : "FineText uses your connected account until the schedule ends or you disconnect. Refreshes run while the app is closed. Each successful refresh costs \(price) \(price == 1 ? "point" : "points").")
          }
        }
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("Server Tracking")
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
      .disabled(busy)
      .interactiveDismissDisabled(busy)
      .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
      .confirmationDialog("Schedule up to \(count) paid refreshes?", isPresented: $confirming, titleVisibility: .visible) {
        Button("Schedule") { Task { await update(stop: false) } }
      }
      .alert("Tracking unavailable", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        Button("OK", role: .cancel) {}
      } message: { Text(failure ?? "") }
    }
    #if os(macOS)
    .frame(width: 470, height: 440)
    #endif
    .sensoryFeedback(.selection, trigger: count)
    .sensoryFeedback(.success, trigger: history?.remaining) { old, new in old != nil && old != new }
    .task {
      busy = true
      defer { busy = false }
      do {
        history = try await PerformanceTrackingService.sync(post, force: true)
        if history?.remaining == 0 { price = try await PostServer.prices()["analytics"] }
      } catch { failure = error.localizedDescription }
    }
  }

  private func update(stop: Bool) async {
    busy = true
    defer { busy = false }
    do {
      if stop {
        try await PerformanceTrackingService.stop(post)
        dismiss()
      } else {
        guard let price else { return }
        try PerformanceTrackingService.registerOwner(post)
        history = try await PostServer.observe(postID: post.id, remoteID: post.remotePostID, publishedAt: post.publishedAt,
          account: PublishingAccountSnapshot(account), schedule: count, sixHourly: true, expectedPrice: price,
          deadline: post.trackingPausedByUser == nil ? post.publishedAt.addingTimeInterval(PublishedPost.trackingPeriod) : nil)
      }
    } catch { failure = error.localizedDescription }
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
    let live = Set(accounts.filter { !$0.isSimulated && $0.analyticsPermission.canCollectAnalytics }.map(\.id))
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
  func confirmRefresh(_ request: RefreshConfirmation) -> some View {
    overlay {
      if request.loading { ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 14)) }
    }
    .confirmationDialog(request.prompt ?? "", isPresented: Binding(get: { request.prompt != nil },
      set: { if !$0 { request.prompt = nil } }), titleVisibility: .visible) {
        Button("Refresh") { request.action?(); request.action = nil }
        Button("Cancel", role: .cancel) { request.action = nil }
    }
    .alert("Couldn’t load prices", isPresented: Binding(get: { request.failure != nil },
      set: { if !$0 { request.failure = nil } })) { Button("OK") {} } message: { Text(request.failure ?? "") }
  }
}
