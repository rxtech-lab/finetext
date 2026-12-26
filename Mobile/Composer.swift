import SwiftData
import SwiftUI

struct Composer: View {
  @Query(sort: \PlatformComposition.updatedAt, order: .reverse) private var posts: [PlatformComposition]
  @Query(sort: \ContentDraft.updatedAt, order: .reverse) private var drafts: [ContentDraft]
  @State private var filter: UUID?
  @State private var creating = false

  var body: some View {
    let visible = posts.filter { filter == nil || filter == $0.draftID }
    List {
      if !drafts.isEmpty {
        Picker("Draft", selection: $filter) {
          Text("All drafts").tag(nil as UUID?)
          ForEach(drafts) { Text($0.displayTitle).tag(Optional($0.id)) }
        }
      }
      if visible.isEmpty {
        ContentUnavailableView("No posts yet", systemImage: "paperplane",
                               description: Text("Create a post from a draft or run a flow to prepare posts."))
      } else {
        ForEach(visible) { CompositionLink(post: $0) }
      }
    }
    .toolbar { Button("New Post", systemImage: "plus") { creating = true }.disabled(drafts.isEmpty) }
    .sheet(isPresented: $creating) {
      if let draft = drafts.first(where: { $0.id == filter }) ?? drafts.first { PostEditor(draft: draft, chooseDraft: true) }
    }
  }
}

struct CompositionLink: View {
  let post: PlatformComposition

  var body: some View {
    NavigationLink {
      PostDetail(post: post)
    } label: {
      VStack(alignment: .leading, spacing: 7) {
        HStack {
          Label(post.destinationName, systemImage: post.destinationSymbol).font(.headline)
          Spacer()
          if post.isLockedAfterPublish {
            Label("Published", systemImage: "checkmark.seal.fill")
              .font(.caption.weight(.medium)).foregroundStyle(.green)
          }
        }
        Text(post.title.isEmpty ? post.caption : post.title).lineLimit(3).font(.subheadline)
        Text(post.updatedAt, style: .relative).font(.caption).foregroundStyle(.secondary)
      }.padding(.vertical, 6)
    }.accessibilityIdentifier("post." + post.platformRaw)
  }
}

struct PostEditor: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var context
  @Environment(Feedback.self) private var feedback
  @Query(sort: \ContentDraft.updatedAt, order: .reverse) private var drafts: [ContentDraft]
  @Query private var accounts: [PublishingAccount]
  @Query(sort: \MediaAsset.createdAt, order: .reverse) private var assets: [MediaAsset]
  let post: PlatformComposition?
  let chooseDraft: Bool
  @State private var draftID: UUID
  @State private var platform: PublishingPlatform
  @State private var title: String
  @State private var caption: String
  @State private var hashtagsRaw: String
  @State private var visibility: PostVisibility
  @State private var referenceList: String?
  @State private var accountID: UUID?
  @State private var media: [UUID]

  init(draft: ContentDraft? = nil, chooseDraft: Bool = false, post: PlatformComposition? = nil) {
    self.post = post
    self.chooseDraft = chooseDraft
    _draftID = State(initialValue: post?.draftID ?? draft?.id ?? UUID())
    _platform = State(initialValue: post?.platform ?? .x)
    _title = State(initialValue: post?.title ?? "")
    _caption = State(initialValue: post?.caption ?? draft?.plainText ?? "")
    _hashtagsRaw = State(initialValue: post?.hashtagsRaw ?? "")
    _visibility = State(initialValue: post?.visibility ?? .publicPost)
    _referenceList = State(initialValue: post?.referenceList)
    _accountID = State(initialValue: post?.accountID)
    _media = State(initialValue: post?.mediaAssetIDs ?? [])
  }

  var body: some View {
    EditorSheet(title: post == nil ? "New Post" : "Edit Post",
                disabled: caption.trimmed.isEmpty && media.isEmpty, save: save) {
      if chooseDraft {
        Picker("Draft", selection: $draftID) {
          ForEach(drafts) { Text($0.displayTitle).tag($0.id) }
        }.onChange(of: draftID) { _, id in
          caption = drafts.first { $0.id == id }?.plainText ?? ""
          referenceList = nil
        }
      }
      if post == nil {
        Picker("Platform", selection: $platform) {
          ForEach(PublishingPlatform.socialPlatforms) { PlatformLabel(platform: $0).tag($0) }
        }.onChange(of: platform) { _, value in
          accountID = accounts.publishingAccount(for: value, id: nil)?.id
          if value == .flowcyBlog || value == .medium, let draft = drafts.first(where: { $0.id == draftID }) {
            if title.isEmpty { title = draft.displayTitle }
            if caption == draft.plainText { caption = draft.textMarkdown }
          }
        }
      }
      Picker("Account", selection: $accountID) {
        Text("Share manually").tag(nil as UUID?)
        ForEach(accounts.filter { $0.platform == platform }) { Text($0.accountLabel).tag(Optional($0.id)) }
      }
      TextField(platform == .medium ? "Story title" : "Title", text: $title)
      if platform == .medium {
        Picker("Visibility", selection: $visibility) {
          Text("Public").tag(PostVisibility.publicPost)
          Text("Unlisted").tag(PostVisibility.unlisted)
          Text("Medium Draft").tag(PostVisibility.privatePost)
        }
        let tags = MediumPublishingConnector.normalizedTags(
          from: hashtagsRaw.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init)
        )
        Section {
          TextField("swift, productivity, writing", text: $hashtagsRaw)
        } header: {
          Text("Tags (\(tags.count) / 5)")
        } footer: {
          if tags.count > 5 {
            Text("Medium allows up to 5 tags. Only the first 5 will be sent.").foregroundStyle(.orange)
          }
        }
      }
      Section {
        TextEditor(text: $caption).frame(minHeight: 160).accessibilityLabel("Caption")
        let list = drafts.first { $0.id == draftID }?.referenceListForPost
        if list != nil || referenceList != nil {
          Toggle("Include References", isOn: Binding(
            get: { referenceList != nil },
            set: { referenceList = $0 ? list : nil }
          ))
          .sensoryFeedback(.selection, trigger: referenceList)
          if let referenceList {
            Text(referenceList).font(.footnote).foregroundStyle(.secondary)
            if let list, list != referenceList {
              Button("Update from Draft") { self.referenceList = list }
            }
          }
        }
      } header: { Text(platform.textLabel) } footer: {
        if let limit = post?.captionLimit ?? platform.characterLimit {
          let count = PlatformComposition.outputCaption(caption, references: referenceList).count
          Text("\(count) / \(limit)").foregroundStyle(count > limit ? Color.red : Color.secondary)
        }
      }
      if !assets.isEmpty {
        Section("Media") {
          ForEach(assets) { asset in
            Toggle(asset.title, isOn: Binding(get: { media.contains(asset.id) }, set: { on in
              if on { media.append(asset.id) } else { media.removeAll { $0 == asset.id } }
            }))
          }
        }
      }
    }
  }

  private func save() {
    let item = post ?? PlatformComposition(draftID: draftID, platform: platform)
    if post == nil { context.insert(item) }
    item.prepareForEdit()
    item.title = title.trimmed
    item.caption = caption
    if platform == .medium {
      item.hashtagsRaw = hashtagsRaw
      item.visibility = visibility
    }
    item.referenceList = referenceList
    item.mediaAssetIDs = media
    item.accountID = accountID
    if feedback.save(context, "Post saved") { dismiss() }
  }
}

struct PostDetail: View {
  let post: PlatformComposition
  @Environment(\.openURL) private var openURL
  @Environment(\.modelContext) private var context
  @Environment(\.storageHealth) private var health
  @Environment(Feedback.self) private var feedback
  @Query private var accounts: [PublishingAccount]
  @Query private var assets: [MediaAsset]
  @Query private var runs: [WorkflowRun]
  @State private var editing = false
  @State private var sharing = false
  @State private var attaching = false
  @State private var confirming = false
  @State private var publishing = false

  private var media: [MediaAsset] {
    post.mediaAssetIDs.compactMap { id in assets.first { $0.id == id } }
  }

  private var run: WorkflowRun? { runs.first { $0.id == post.runID } }

  private var text: String {
    [post.title, post.outputCaption, post.outputDescription, post.hashtagsRaw].filter { !$0.isEmpty }.joined(separator: "\n\n")
  }

  var body: some View {
    let account = accounts.first { $0.id == post.accountID && $0.platform == post.platform }
    let service = PublishingService(context: context)
    let issues = service.validate(composition: post, mediaAssets: media, account: account)
    let missing = media.count != post.mediaAssetIDs.count || media.contains { !$0.fileExists() }
    List {
      Section {
        if post.platform == .flowcyBlog { BlogOptions(composition: post) }
        if !post.title.isEmpty { Text(post.title).font(.title2.bold()) }
        Text(post.outputCaption).textSelection(.enabled)
        if !post.outputDescription.isEmpty { Text(post.outputDescription) }
        if !post.hashtagsRaw.isEmpty { Text(post.hashtagsRaw).foregroundStyle(.tint) }
        ForEach(media) { asset in
          ShareLink(item: asset.localURL()) { Label(asset.title, systemImage: asset.kind.symbolName) }
        }
        if missing { Text("An attachment is missing. Edit this post before sharing.").foregroundStyle(.red) }
      }
      Section {
        if post.isLockedAfterPublish {
          Label("Published", systemImage: "checkmark.seal.fill")
            .foregroundStyle(.green)
            .accessibilityIdentifier("composer.published")
        }
        if post.supportsBrowser,
           let plan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(post), hasMedia: !media.isEmpty) {
          Button("Share in Browser", systemImage: "safari") { shareInBrowser(plan) }
            .disabled(missing)
            .accessibilityIdentifier("composer.browser")
        }
        Button("Share Post", systemImage: "square.and.arrow.up") { sharing = true }.disabled(missing)
        Button("Add Published Link", systemImage: "link") { attaching = true }
      }
      if let account {
        Section(account.accountLabel) {
          ForEach(issues) { issue in Text(issue.message) }
          if account.isSimulated {
            Text("Demo account").foregroundStyle(.secondary)
          } else if let attempt = service.fetchAttempts(for: post.id).first(where: { $0.accountID == account.id }),
                    [.processing, .needsVerification, .uploading].contains(attempt.state) {
            Text(attempt.errorMessage ?? attempt.state.displayName)
            Button("Check Status", systemImage: "arrow.clockwise") {
              Haptics.select()
              publishing = true
              Task {
                defer { publishing = false }
                do {
                  _ = try await service.verifyAttempt(attempt, composition: post, mediaAssets: media, account: account,
                    workflowName: run?.workflowName ?? "Manual", workflowVersionNumber: run?.workflowVersionNumber ?? 1)
                  feedback.show(attempt.errorMessage ?? attempt.state.displayName, error: attempt.state == .rejected)
                } catch { feedback.show(error.localizedDescription, error: true) }
              }
            }
          } else if !post.isLockedAfterPublish && account.publishingPermission.canDirectPublish {
            if post.platform != .flowcyBlog { PublishingRate(media: media) }
            Button("Publish", systemImage: "paperplane") { confirming = true }
              .disabled(!health.isPersistent || missing || issues.contains { $0.severity == .blocker })
              .confirmationDialog("Publish to \(account.accountLabel) now?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Publish Now") { publish(account) }
              }
          }
        }
      }
    }
    .navigationTitle(post.destinationName)
    .toolbar { Button("Edit") { editing = true } }
    .disabled(publishing)
    .overlay { if publishing { ProgressView("Publishing…").padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
    .sheet(isPresented: $editing) { PostEditor(post: post) }
    .sheet(isPresented: $sharing) { SharePost(text: text, files: media.map { $0.localURL() }) }
    .sheet(isPresented: $attaching) {
      PublishedLinkSheet(source: post) { _ in feedback.show("Marked as published") }
    }
  }

  private func shareInBrowser(_ plan: BrowserSharePlan) {
    Haptics.select()
    if plan.copiesTextToClipboard && !plan.composedText.isEmpty {
      UIPasteboard.general.string = plan.composedText
    }
    openURL(plan.url) { opened in
      if opened {
        attaching = true
      } else {
        feedback.show("Couldn’t open \(post.destinationName) in your browser", error: true)
      }
    }
  }

  private func publish(_ account: PublishingAccount) {
    guard !publishing, !account.isSimulated else { return }
    publishing = true
    Task {
      defer { publishing = false }
      do {
        let result = try await PublishingService(context: context).publish(
          composition: post, mediaAssets: media, account: account, workflowName: run?.workflowName ?? "Manual",
          workflowVersionNumber: run?.workflowVersionNumber ?? 1, storageHealth: health)
        feedback.show(result.attempt.errorMessage ?? result.attempt.state.displayName, error: result.post == nil && result.attempt.state != .processing)
      } catch { feedback.show(error.localizedDescription, error: true) }
    }
  }
}

private struct SharePost: UIViewControllerRepresentable {
  let text: String
  let files: [URL]

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let items: [Any] = (text.isEmpty ? [] : [text as Any]) + files
    return UIActivityViewController(activityItems: items, applicationActivities: nil)
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
