import SwiftUI
import AVKit
import UniformTypeIdentifiers
import RxAuthSwift

struct FlowcyBlogView: View {
  @Environment(StudioController.self) private var studio
  #if os(iOS)
  private var providers: ProviderStore { studio.providers }
  #else
  @Environment(ProviderStore.self) private var providers
  #endif
  @State private var signIn = false
  @State private var page: BlogPage?
  @State private var offset = 0
  @State private var busy = false
  @State private var problem: String?
  @State private var document: BlogDocument?
  @State private var demoPost = BlogDocument(id: UUID(), publishedAt: "demo", slug: "inside-flowcy", translations: [
    BlogTranslation(locale: "en", title: "Inside the Flowcy workspace", markdown: "## From an issue to a release\n\nStart with a task and follow its pull request through review."),
    BlogTranslation(locale: "zh-HK", title: "走進 Flowcy 工作區", markdown: "## 從議題到發佈\n\n從任務開始，跟進拉取請求的審核進度。")
  ])

  private var account: FlowcyAccount { providers.flowcy }
  private var demo: Bool { FineTextSession.current == .demo }

  var body: some View {
    VStack(spacing: 18) {
      HStack {
        Label(demo ? "Demo blog" : account.user?.email ?? account.user?.name ?? "RxLab account", systemImage: "person.crop.circle")
          .lineLimit(1)
          .foregroundStyle(.secondary)
        Spacer()
        if page != nil {
          Button("Refresh", systemImage: "arrow.clockwise") { Task { await load(offset) } }
            .labelStyle(.iconOnly)
          Button("New Post", systemImage: "square.and.pencil") { document = BlogDocument() }
            .buttonStyle(.borderedProminent).disabled(demo)
        }
      }
      .controlSize(.large)
      if !demo && !account.isSignedIn {
        ContentUnavailableView {
          Label("Connect Flowcy Blog", systemImage: "newspaper")
        } description: {
          Text("Sign in with your RxLab admin account to publish posts and see reader activity.")
        } actions: {
          Button("Sign in with RxLab") { signIn = true }
            .buttonStyle(.borderedProminent)
            .disabled(!account.isConfigured || FineTextSession.current != .normal)
          if !account.isConfigured { Text("RxLab sign-in is not configured for this build.").foregroundStyle(.secondary) }
        }
      } else if let problem {
        ContentUnavailableView {
          Label("Cannot Load Posts", systemImage: "exclamationmark.triangle")
        } description: { Text(problem) } actions: {
          Button("Try Again") { Task { await load(offset) } }
        }
      } else if let page {
        if page.posts.isEmpty {
          ContentUnavailableView("No Posts Yet", systemImage: "newspaper", description: Text("Choose New Post to start a multilingual draft."))
        } else {
          #if os(iOS)
          List(page.posts) { post in
            VStack(alignment: .leading, spacing: 12) {
              HStack {
                Button(post.titles.first?.title ?? post.slug) { open(post) }
                  .font(.headline).multilineTextAlignment(.leading)
                Spacer()
                if post.publishedAt != nil && !demo {
                  Link(destination: post.url) { Image(systemName: "arrow.up.right.square") }
                }
              }.buttonStyle(.borderless)
              Text(([post.publishedAt == nil ? "Draft" : "Published"] + post.titles.map(\.locale)).joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
              LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), alignment: .leading)], alignment: .leading, spacing: 10) {
                metric("Reads", post.reads.formatted())
                metric("Likes", post.likes.formatted())
                metric("Avg. stay", Duration.seconds(post.averageSeconds).formatted(.time(pattern: .minuteSecond)))
                metric("Finish rate", post.finishRate.formatted(.percent.precision(.fractionLength(1))))
              }
            }.padding(.vertical, 8)
          }.listStyle(.plain)
          #else
          Table(page.posts) {
            TableColumn("Post") { post in
              VStack(alignment: .leading, spacing: 4) {
                Button(post.titles.first?.title ?? post.slug) { open(post) }
                  .buttonStyle(.link).lineLimit(1)
                Text(([post.publishedAt == nil ? "Draft" : "Published"] + post.titles.map(\.locale)).joined(separator: " · "))
                  .font(.caption).foregroundStyle(.secondary)
              }.padding(.vertical, 7)
            }.width(min: 175, ideal: 330)
            TableColumn("Reads") { Text($0.reads.formatted()) }.width(70)
            TableColumn("Likes") { Text($0.likes.formatted()) }.width(65)
            TableColumn("Avg. stay") { Text(Duration.seconds($0.averageSeconds).formatted(.time(pattern: .minuteSecond))) }.width(85)
            TableColumn("Finish rate") { Text($0.finishRate.formatted(.percent.precision(.fractionLength(1)))) }.width(95)
            TableColumn("") { post in
              HStack {
                if post.publishedAt != nil && !demo {
                  Link(destination: post.url) { Image(systemName: "arrow.up.right.square") }.help("Open Post")
                }
                Button("Edit", systemImage: "pencil") { open(post) }.labelStyle(.iconOnly).help("Edit Post")
              }.buttonStyle(.borderless)
            }.width(60)
          }
          #endif
          HStack {
            Text("Stay time counts visible time per read. Finish rate measures reaching the end of a post.")
              .font(.caption).foregroundStyle(.secondary)
            Spacer()
            if offset > 0 { Button("Previous") { Task { await load(offset - 50) } } }
            if let next = page.nextOffset { Button("Next") { Task { await load(next) } } }
          }
        }
      } else {
        Spacer()
      }
    }
    .padding(22)
    .disabled(busy)
    .overlay { if busy { ProgressView().padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
    #if os(iOS)
    .sheet(isPresented: $signIn) { FlowcySignIn { Haptics.success() } }
    .sensoryFeedback(.selection, trigger: document != nil)
    #else
    .sheet(isPresented: $signIn) { FlowcySignInSheet {} }
    #endif
    .sheet(item: $document) { value in
      BlogEditor(initial: value, demo: demo) {
        studio.showOverlay("Post saved", symbol: "checkmark.circle")
        Task { await load(0) }
      }
    }
    .task(id: account.user?.id) {
      page = nil
      problem = nil
      if demo || account.isSignedIn { await load(0) }
    }
  }

  #if os(iOS)
  private func metric(_ name: String, _ value: String) -> some View {
    VStack(alignment: .leading) {
      Text(name).font(.caption).foregroundStyle(.secondary)
      Text(value).font(.body.monospacedDigit().weight(.medium))
    }
  }
  #endif

  private func load(_ start: Int) async {
    busy = true
    defer { busy = false }
    problem = nil
    do {
      if demo, let id = demoPost.id {
        let sample = BlogSummary(id: id, slug: demoPost.slug, titles: demoPost.translations.map { BlogTitle(locale: $0.locale, title: $0.title) },
                                 publishedAt: "demo", reads: 1240, likes: 82, averageSeconds: 96, finishRate: 0.74)
        page = BlogPage(posts: [sample], nextOffset: nil)
      } else {
        let result = try await account.blogPage(offset: start)
        try Task.checkCancellation()
        page = result
      }
      offset = start
    } catch {
      if !Task.isCancelled { page = nil; problem = error.localizedDescription }
    }
  }

  private func open(_ post: BlogSummary) {
    if demo { document = demoPost; return }
    busy = true
    Task {
      defer { busy = false }
      do { document = try await account.blogPost(post.id) }
      catch { studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true) }
    }
  }
}

private struct BlogEditor: View {
  enum Attachment { case cover, video, image }
  enum Confirmation: String, Identifiable {
    case discard = "Discard Changes?", remove = "Remove This Translation?", publish = "Publish Post?", update = "Update Published Post?"
    var id: String { rawValue }
  }
  @Environment(\.dismiss) private var dismiss
  #if os(iOS)
  private var providers: ProviderStore { studio.providers }
  #else
  @Environment(ProviderStore.self) private var providers
  #endif
  @Environment(StudioController.self) private var studio
  let initial: BlogDocument
  let demo: Bool
  let saved: () -> Void
  @State private var post: BlogDocument
  @State private var index = 0
  @State private var attachment: Attachment?
  @State private var picking = false
  @State private var status: String?
  @State private var failure: String?
  @State private var confirmation: Confirmation?
  @State private var showingMedia = false

  init(initial: BlogDocument, demo: Bool, saved: @escaping () -> Void) {
    self.initial = initial
    self.demo = demo
    self.saved = saved
    _post = State(initialValue: initial)
  }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Text("URL slug")
          TextField("example-post", text: $post.slug).textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
          Button("Media", systemImage: "photo.on.rectangle") { showingMedia = true }
        }
        HStack {
          Picker("Language", selection: $index) {
            ForEach(post.translations.indices, id: \.self) { i in
              Text(BlogTranslation.name(post.translations[i].locale)).tag(i)
            }
          }.labelsHidden()
            #if os(iOS)
            .pickerStyle(.menu)
            #else
            .pickerStyle(.segmented)
            #endif
          Menu("Languages", systemImage: "plus") {
            ForEach(BlogTranslation.languages.filter { code in !post.translations.contains { $0.locale == code } }, id: \.self) { code in
              Button(BlogTranslation.name(code)) {
                post.translations.append(BlogTranslation(locale: code))
                index = post.translations.count - 1
              }
            }
            if post.translations.count > 1 {
              Divider()
              Button("Remove Translation", role: .destructive) { confirmation = .remove }
            }
          }.fixedSize()
        }
        TextField("Title", text: $post.translations[index].title)
          .textFieldStyle(.plain).font(.title.bold())
        Divider()
        HStack {
          Text("Markdown").foregroundStyle(.secondary)
          Spacer()
          if let draft = studio.activeDraft, post.translations[index].markdown.isEmpty {
            Button("Use Draft Text") {
              post.translations[index].markdown = draft.textMarkdown
              if post.translations[index].title.isEmpty { post.translations[index].title = draft.title }
            }.help(draft.title)
          }
          Button("Insert Image", systemImage: "photo") { choose(.image) }.disabled(demo)
        }
        TextEditor(text: $post.translations[index].markdown).id(post.translations[index].locale)
          .font(.system(.body, design: .monospaced))
          .scrollContentBackground(.hidden)
        Divider()
        HStack {
          if !post.valid { Text("Use a lowercase URL slug and give every language a title.").font(.caption).foregroundStyle(.secondary) }
          Spacer()
          if post.publishedAt == nil {
            Button("Save Draft") { save(false) }.disabled(!post.valid || demo)
          }
          Button(post.publishedAt == nil ? "Publish…" : "Update…") {
            confirmation = post.publishedAt == nil ? .publish : .update
          }.disabled(!post.valid || demo).buttonStyle(.borderedProminent)
        }
      }
      .padding(20)
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .navigationTitle(initial.id == nil ? "New Blog Post" : "Edit Blog Post")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { if initial == post { dismiss() } else { confirmation = .discard } }
        }
      }
      .navigationDestination(isPresented: $showingMedia) { media }
    }
    #if os(macOS)
    .frame(minWidth: 720, idealWidth: 800, maxWidth: .infinity, minHeight: 570, idealHeight: 650, maxHeight: .infinity)
    #else
    .sensoryFeedback(.selection, trigger: index)
    .sensoryFeedback(.selection, trigger: showingMedia)
    .sensoryFeedback(.error, trigger: failure != nil) { _, failed in failed }
    #endif
    .disabled(status != nil)
    .interactiveDismissDisabled(initial != post || status != nil)
    .overlay(alignment: .bottom) {
      if let status {
        HStack { ProgressView().controlSize(.small); Text(status) }
          .padding().background(.regularMaterial, in: Capsule()).padding()
      }
    }
    .confirmationDialog(confirmation?.rawValue ?? "", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible, presenting: confirmation) { action in
      switch action {
      case .discard: Button("Discard", role: .destructive) { dismiss() }
      case .remove: Button("Remove", role: .destructive) {
        let old = index
        index = 0
        post.translations.remove(at: old)
      }
      case .publish: Button("Publish") { save(true) }
      case .update: Button("Update") { save(true) }
      }
    }
    .alert("Blog Post", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK") {}
    } message: { Text(failure ?? "") }
    .fileImporter(isPresented: $picking, allowedContentTypes: attachment == .video ? [.mpeg4Movie, UTType(filenameExtension: "webm") ?? .movie] : [.png, .jpeg, .gif, .webP]) { result in
      guard let attachment else { return }
      do { upload(try result.get(), as: attachment) }
      catch { failure = error.localizedDescription }
    }
  }

  private var media: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack {
          Text("Cover Image").font(.headline)
          Spacer()
          Button("Choose Image…") { choose(.cover) }.disabled(demo)
          if post.cover != nil { Button("Remove") { post.cover = nil } }
        }
        if let cover = post.cover {
          AsyncImage(url: URL(string: cover, relativeTo: FlowcyEndpoint.mediaBaseURL)) { image in
            image.resizable().scaledToFit()
          } placeholder: { ProgressView() }.frame(maxWidth: .infinity, maxHeight: 260)
        }
        Divider()
        HStack {
          Text("Video").font(.headline)
          Spacer()
          Button("Choose Video…") { choose(.video) }.disabled(demo)
          if post.video != nil { Button("Remove") { post.video = nil } }
        }
        if let video = post.video, let url = URL(string: video, relativeTo: FlowcyEndpoint.mediaBaseURL)?.absoluteURL {
          BlogVideo(url: url).id(video)
        }
        Text("All languages share the cover and video. The player appears below the cover, before the post text.")
          .foregroundStyle(.secondary)
      }.padding(24)
    }
    .navigationTitle("Post Media")
  }

  private func choose(_ kind: Attachment) {
    #if os(iOS)
    Haptics.tap()
    #endif
    attachment = kind
    picking = true
  }

  private func upload(_ file: URL, as kind: Attachment) {
    status = "Uploading…"
    Task {
      defer { status = nil }
      do {
        let path = try await providers.flowcy.uploadBlogFile(file, video: kind == .video)
        switch kind {
        case .cover: post.cover = path
        case .video: post.video = path
        case .image: post.translations[index].markdown += "\n\n![Image](\(path))\n"
        }
      } catch { failure = error.localizedDescription }
    }
  }

  private func save(_ publish: Bool) {
    status = "Saving…"
    Task {
      defer { status = nil }
      do {
        try await providers.flowcy.saveBlog(post, publish: publish)
        dismiss()
        saved()
      } catch { failure = error.localizedDescription }
    }
  }
}

private struct BlogVideo: View {
  let url: URL
  @State private var player: AVPlayer?
  var body: some View {
    VideoPlayer(player: player).frame(height: 300)
      .onAppear { player = AVPlayer(url: url) }
      .onDisappear { player?.pause(); player = nil }
  }
}
