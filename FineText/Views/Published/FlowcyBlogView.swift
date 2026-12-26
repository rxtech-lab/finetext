import SwiftUI
import AVKit
import UniformTypeIdentifiers
import RxAuthSwift

struct BlogOptions: View {
  @Environment(StudioController.self) private var studio
  let composition: PlatformComposition
  @State private var editing = false

  var body: some View {
    let account = studio.accounts.publishingAccount(for: .flowcyBlog, id: composition.accountID)
    Button("Languages & Media", systemImage: "globe") { editing = true }
      .accessibilityIdentifier("blog.options")
      .sheet(isPresented: $editing) {
        BlogEditor(initial: composition.blogDocument, account: account) { document in
          guard document != composition.blogDocument else { return }
          try composition.applyBlog(document)
          try studio.context.save()
          studio.reloadAll()
          studio.showOverlay("Blog draft saved", symbol: "checkmark.circle")
        }
      }
  }
}

struct BlogUpdate: View {
  @Environment(StudioController.self) private var studio
  let post: PublishedPost
  @State private var document: BlogDocument?
  @State private var loading = false
  @State private var error: String?

  var body: some View {
    if let account = studio.accounts.first(where: { $0.id == post.accountID && $0.platform == .flowcyBlog }),
       account.publishingPermission.canDirectPublish, !account.isSimulated,
       let id = UUID(uuidString: post.remotePostID) {
      Button("Edit Blog Post", systemImage: "pencil") {
        loading = true
        Task {
          defer { loading = false }
          do {
            let client = FlowcyAccount.shared
            try client.requireBlogAccount(account.remoteAccountID)
            let latest = try await client.blogPost(id)
            try client.requireBlogAccount(account.remoteAccountID)
            guard latest.id == id, latest.publishedAt != nil, !latest.translations.isEmpty else {
              throw APIError.http(404, "Published blog post not found.")
            }
            document = latest
          } catch { self.error = error.localizedDescription }
        }
      }
      .disabled(loading)
      .overlay { if loading { ProgressView().controlSize(.small) } }
      .alert("Blog Post", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
        Button("OK") {}
      } message: { Text(error ?? "") }
      .sheet(item: $document) { latest in
        BlogEditor(initial: latest, account: account, update: true) { result in
          guard let primary = result.translations.first else { return }
          post.title = primary.title
          post.caption = primary.markdown
          post.languageCode = primary.locale
          post.publishedURL = result.url.absoluteString
          // Preserve any newer local draft. An unchanged receipt can adopt the
          // complete remote Markdown, including the already uploaded media.
          if let source = studio.compositions.first(where: { $0.id == post.compositionID }),
             source.isLockedAfterPublish, source.contentHash == post.approvedContentHash {
            try source.applyBlog(result)
            source.mediaAssetIDs = []
            source.referenceList = nil
            source.isLockedAfterPublish = true
            source.approvedContentHash = source.contentHash
            post.approvedContentHash = source.contentHash
          }
          try studio.context.save()
          studio.reloadAll()
          studio.showOverlay("Blog post updated", symbol: "checkmark.circle")
        }
      }
    }
  }
}


private struct BlogEditor: View {
  enum Attachment { case cover, video, image }
  enum Confirmation: String, Identifiable {
    case discard = "Discard Changes?", remove = "Remove This Translation?", update = "Update Published Post?"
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
  let account: PublishingAccount?
  let update: Bool
  let saved: (BlogDocument) throws -> Void
  private var canUpload: Bool {
    FineTextSession.current == .normal && account?.isSimulated == false && account?.publishingPermission.canDirectPublish == true
  }
  @State private var post: BlogDocument
  @State private var index = 0
  @State private var attachment: Attachment?
  @State private var picking = false
  @State private var status: String?
  @State private var failure: String?
  @State private var confirmation: Confirmation?
  @State private var showingMedia = false

  init(initial: BlogDocument, account: PublishingAccount?, update: Bool = false, saved: @escaping (BlogDocument) throws -> Void) {
    self.initial = initial
    self.account = account
    self.update = update
    self.saved = saved
    _post = State(initialValue: initial)
  }

  private var availableLanguages: [String] {
    BlogTranslation.languages.filter { code in !post.translations.contains { $0.locale == code } }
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
            if !availableLanguages.isEmpty {
              Menu("Change Language") {
                ForEach(availableLanguages, id: \.self) { code in
                  Button(BlogTranslation.name(code)) { post.translations[index].locale = code }
                }
              }
              Section("Add Translation") {
                ForEach(availableLanguages, id: \.self) { code in
                  Button(BlogTranslation.name(code)) {
                    post.translations.append(BlogTranslation(locale: code))
                    index = post.translations.count - 1
                  }
                }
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
          Button("Insert Image", systemImage: "photo") { choose(.image) }.disabled(!canUpload)
        }
        TextEditor(text: $post.translations[index].markdown).id(post.translations[index].locale)
          .font(.system(.body, design: .monospaced))
          .scrollContentBackground(.hidden)
        Divider()
        HStack {
          if !post.valid { Text("Check the URL slug, language and title before publishing.").font(.caption).foregroundStyle(.secondary) }
          Spacer()
          if update {
            Button("Update…") { confirmation = .update }.disabled(!post.valid).buttonStyle(.borderedProminent)
          } else {
            Button("Save Draft") { save() }.buttonStyle(.borderedProminent)
          }
        }
      }
      .padding(20)
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .navigationTitle(update ? "Edit Blog Post" : "Compose Blog Post")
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
      case .update: Button("Update") { save() }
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
          Button("Choose Image…") { choose(.cover) }.disabled(!canUpload)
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
          Button("Choose Video…") { choose(.video) }.disabled(!canUpload)
          if post.video != nil { Button("Remove") { post.video = nil } }
        }
        if let video = post.video, let url = URL(string: video, relativeTo: FlowcyEndpoint.mediaBaseURL)?.absoluteURL {
          BlogVideo(url: url).id(video)
        }
        Text("All languages share the cover and video. The player appears below the cover, before the post text.")
          .foregroundStyle(.secondary)
        if !update {
          Text("The first attached image becomes the cover if none is set. Other images appear after the text. Attach only one video.")
            .foregroundStyle(.secondary)
        }
        if !canUpload { Text("Select a connected Flowcy Blog account to upload files.").font(.caption) }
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
        try providers.flowcy.requireBlogAccount(account?.remoteAccountID ?? "")
        let path = try await providers.flowcy.uploadBlogFile(file, video: kind == .video)
        switch kind {
        case .cover: post.cover = path
        case .video: post.video = path
        case .image: post.translations[index].markdown += "\n\n![Image](\(path))\n"
        }
      } catch { failure = error.localizedDescription }
    }
  }

  private func save() {
    status = "Saving…"
    Task {
      defer { status = nil }
      do {
        if update {
          try providers.flowcy.requireBlogAccount(account?.remoteAccountID ?? "")
          try saved(await providers.flowcy.saveBlog(post, publish: true))
        } else {
          try saved(post)
        }
        #if os(iOS)
        Haptics.tap()
        #endif
        dismiss()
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
