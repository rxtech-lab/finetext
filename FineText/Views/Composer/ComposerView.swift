import AppKit
import SwiftUI

/// Step 5 & 6: Three-column platform composer with per-destination editable captions, shared media tray,
/// platform-native previews, validation checks, export fallback, and explicit Publish Confirmation sheet.
struct ComposerView: View {
  @Environment(StudioController.self) private var studio
  @State private var selectedCompositionID: UUID?
  @State private var addingVariant: WorkflowStepDefinition?
  @State private var deletingVariant: PlatformComposition?
  @State private var showPublishConfirmSheet = false
  @State private var previewVideo: MediaAsset?
  @State private var showComposeVideoSheet = false
  @State private var linkTarget: PlatformComposition?
  @State private var showMediaSheet = false
  @State private var choosingText: PostTextField?
  // A saved account or batch checkbox must never opt a draft into metered X publishing.
  @State private var directXAccounts: [UUID: UUID] = [:]
  // Tracks compositions explicitly switched to Web browser mode when a connected account also exists.
  @State private var browserModeCompositions: Set<UUID> = []

  private var activeCompositions: [PlatformComposition] {
    studio.compositions(for: studio.activeRun?.id)
  }

  private var selectedComposition: PlatformComposition? {
    if let id = selectedCompositionID {
      return activeCompositions.first { $0.id == id }
    }
    return activeCompositions.first
  }

  private var directCompositions: [PlatformComposition] {
    activeCompositions.filter { $0.platform != .custom && !usesBrowser($0) }
  }

  private func usesBrowser(_ comp: PlatformComposition) -> Bool {
    comp.supportsBrowser && accountFor(comp) == nil
  }

  var body: some View {
    VStack(spacing: 0) {
      headerBar
      Divider()

      if activeCompositions.isEmpty {
        emptyState
      } else {
        HSplitView {
          destinationsColumn
            .frame(minWidth: 200, idealWidth: 220, maxWidth: 260, maxHeight: .infinity)
          editorColumn
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
          previewAndChecksColumn
            .frame(minWidth: 270, idealWidth: 310, maxWidth: 360, maxHeight: .infinity)
        }
      }

      Divider()
      footerActionBar
    }
    .onChange(of: activeCompositions.map(\.id), initial: true) { _, ids in
      if let selectedCompositionID, ids.contains(selectedCompositionID) { return }
      #if DEBUG
      if FineTextSession.current == .demo && CommandLine.arguments.contains("-FineTextBlogPreview"),
         let blog = activeCompositions.first(where: { $0.platform == .flowcyBlog }) {
        selectedCompositionID = blog.id
        return
      }
      #endif
      selectedCompositionID = ids.first
    }
    .sheet(item: $addingVariant) { step in
      RewriteDestinationSheet(step: step, name: "", steps: [], addingRewrite: false,
                              composerNames: activeCompositions.map(\.destinationName)) { step, name in
        addVariant(step, alias: name)
      }
    }
    .confirmationDialog("Delete this post?", isPresented: Binding(
      get: { deletingVariant != nil }, set: { if !$0 { deletingVariant = nil } }
    ), presenting: deletingVariant) { post in
      Button("Delete Post", role: .destructive) {
        studio.context.delete(post)
        do {
          try studio.context.save()
          studio.reloadAll()
          studio.showOverlay("Deleted post", symbol: "trash")
        } catch {
          studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
        }
      }
    } message: { post in
      Text("Delete “\(post.destinationName)” from Composer? The draft and other posts will stay unchanged.")
    }
    .sheet(isPresented: $showPublishConfirmSheet) {
      PublishConfirmationSheet(
        compositions: directCompositions,
        accounts: studio.accounts,
        mediaAssets: studio.mediaAssets,
        publishingService: studio.publishingService
      ) { eligible in
        for (comp, accountID) in eligible {
          if comp.platform == .x { directXAccounts[comp.id] = accountID }
          selectAccount(accountID, for: comp)
        }
        Task { await studio.publishSelected(eligible) }
      }
    }
    .sheet(item: $previewVideo) { asset in
      VideoPreviewSheet(title: asset.title, url: asset.localURL())
    }
    .sheet(isPresented: $showComposeVideoSheet) {
      ComposeVideoSheet(assets: studio.mediaAssets) { rendered in
        studio.context.insert(rendered)
        if let comp = selectedComposition {
          comp.prepareForEdit()
          var ids = comp.mediaAssetIDs
          ids.append(rendered.id)
          comp.mediaAssetIDs = ids
        }
        try? studio.context.save()
        studio.reloadAll()
        studio.showOverlay("Rendered video attached to \(selectedComposition?.destinationName ?? "post")", symbol: "film.stack")
      }
    }
    .sheet(isPresented: $showMediaSheet) {
      if let comp = selectedComposition { PostMediaSheet(composition: comp) }
    }
    .sheet(item: $choosingText) { field in
      if let comp = selectedComposition { PostTextSheet(field: field, composition: comp) }
    }
    .sheet(item: $linkTarget) { comp in
      PublishedLinkSheet(source: comp) { post in
        studio.selectedPublishedPostID = post.id
        studio.reloadAll()
        studio.showOverlay("Marked \(comp.destinationName) as published", symbol: "checkmark.seal.fill")
      }
    }
  }

  private func addVariant(_ step: WorkflowStepDefinition, alias: String) {
    guard let draft = studio.activeDraft, let platform = step.branchPlatform else { return }
    let post = PlatformComposition(draftID: draft.id, runID: studio.activeRun?.id, platform: platform,
                                   caption: selectedComposition?.caption ?? draft.plainText)
    // Give manual variants an independent key so rerunning a flow never overwrites them.
    if platform == .flowcyBlog {
      post.title = draft.displayTitle
      if selectedComposition == nil { post.caption = draft.textMarkdown }
    }
    post.rewriteStepID = step.id
    post.destinationAlias = alias.isEmpty ? (platform == .custom ? nil : platform.displayName) : alias
    post.customPlatform = step.customPlatform
    post.lastPresetID = step.presetID
    post.manualWordLimit = step.wordLimit
    post.rewriteTone = step.toneRaw
    post.publishURL = step.publishURL
    post.referenceList = selectedComposition?.referenceList
    post.mediaAssetIDs = selectedComposition?.mediaAssetIDs ?? []
    post.selectedForPublish = false
    studio.context.insert(post)
    do {
      try studio.context.save()
      studio.reloadAll()
      selectedCompositionID = post.id
      studio.showOverlay("Added \(post.destinationName). Run Rewrite to adapt the caption.", symbol: "plus.circle")
    } catch {
      studio.context.delete(post)
      studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
    }
  }

  private var headerBar: some View {
    HStack(spacing: 12) {
      Text("Compose posts")
        .font(.headline)
      if let run = studio.activeRun {
        Text("· \(run.workflowName) v\(run.workflowVersionNumber)")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      Spacer()
      ManagePlatformsButton()
      Button("Add Variant", systemImage: "plus") {
        let source = selectedComposition
        var step = WorkflowStepDefinition(kind: .rewrite, branchPlatform: source?.platform ?? .x,
                                          presetID: source?.lastPresetID)
        step.customPlatform = source?.customPlatform
        step.publishURL = source?.publishURL
        addingVariant = step
      }
      .disabled(studio.activeDraft == nil)
      Text(batchStatusSummary)
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.quaternary, in: Capsule())
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 10)
    .background(.bar)
  }

  private var emptyState: some View {
    ContentUnavailableView {
      Label("No Posts to Review", systemImage: "paperplane")
    } description: {
      if studio.activeDraft == nil {
        Text("Open a draft to review its posts.")
      } else if let run = studio.activeRun {
        Text("This run of \(run.workflowName) has no posts yet.")
      } else {
        Text("Add a variant above or run a flow from the editor.")
      }
    } actions: {
      if studio.activeDraft == nil {
        Button("Browse Drafts") { studio.selectedDestination = .drafts }
      } else if let draft = studio.activeDraft, let run = studio.activeRun {
        Button("Open Flows") { studio.openFlow(for: draft, workflowID: run.workflowID) }
      } else {
        Button("Edit Draft") { if let draft = studio.activeDraft { studio.editDraft(draft) } }
        Button("Create Sample Posts") { seedQuickCompositionsFromActiveDraft() }
          .buttonStyle(.borderedProminent)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Left: Destinations

  private var destinationsColumn: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("DESTINATIONS")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
      Divider()

      List(activeCompositions, selection: $selectedCompositionID) { comp in
        let account = accountFor(comp)
        let issues = issuesFor(comp)
        let latestAttempt = studio.publishingService.fetchAttempts(for: comp.id).first { $0.accountID == account?.id }
        let isBlocked = issues.contains { $0.severity == .blocker }

        HStack(alignment: .top, spacing: 8) {
          if comp.isManual {
            Image(systemName: "doc.on.doc").help("Copy or export")
          } else if usesBrowser(comp) {
            Image(systemName: "safari")
              .help("Share separately in your browser")
          } else {
            Toggle("", isOn: Binding(
              get: { comp.selectedForPublish },
              set: { val in
                comp.selectedForPublish = val
                try? studio.context.save()
                studio.reloadAll()
              }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
          }

          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
              Image(systemName: comp.destinationSymbol)
                .font(.caption)
              Text(comp.destinationName)
                .font(.callout.weight(.semibold))
            }
            if let account {
              Text(account.accountLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if comp.isLockedAfterPublish {
              Label("Published", systemImage: "checkmark.seal.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
            } else if let attempt = latestAttempt, attempt.state != .published {
              Label(attempt.state.displayName, systemImage: attempt.state.symbolName)
                .font(.caption2)
                .foregroundStyle(attemptColor(attempt.state))
            } else if account?.publishingPermission == .exportOnly || account?.publishingPermission == .auditPending {
              Text("Export only · Audit pending")
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else if isBlocked {
              Text(issues.first(where: { $0.severity == .blocker })?.suggestedAction ?? "Needs action")
                .font(.caption2)
                .foregroundStyle(.orange)
            } else {
              Text(comp.isManual ? "Copy or export" : usesBrowser(comp) ? "Share in browser" : "Direct · Ready")
                .font(.caption2)
                .foregroundStyle(.green)
            }
          }
        }
        .padding(.vertical, 4)
        .tag(comp.id)
        .contextMenu {
          // A Compose Post step would add its post again on the next run.
          if studio.activeRun?.frozenSteps.contains(where: { $0.id == comp.rewriteStepID && $0.kind == .composePost }) != true {
            Button("Delete Post…", systemImage: "trash", role: .destructive) { deletingVariant = comp }
          }
        }
      }
      .listStyle(.inset)
    }
  }

  // MARK: - Center: Editable Composition

  @ViewBuilder
  private var editorColumn: some View {
    if let comp = selectedComposition {
      let account = accountFor(comp)
      let issues = issuesFor(comp)
      let latestAttempt = studio.publishingService.fetchAttempts(for: comp.id).first { $0.accountID == account?.id }
      let platformAccounts = studio.accounts.filter { $0.platform == comp.platform }
      let sources = studio.postSources(for: comp)
      let manualURL = manualPostURL(for: comp)

      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          // Account, Audience, and Independent Permission Badges
          HStack(spacing: 12) {
            Label(comp.destinationName, systemImage: comp.destinationSymbol)
              .font(.title3.weight(.semibold))

            Spacer()
            if comp.platform == .flowcyBlog {
              Label("Public", systemImage: "globe").foregroundStyle(.secondary)
            } else if !comp.isManual && !usesBrowser(comp) {
              Picker("Audience", selection: Binding(
                get: { comp.visibility },
                set: { val in
                  comp.prepareForEdit()
                  comp.visibility = val
                  try? studio.context.save()
                  studio.reloadAll()
                }
              )) {
                if comp.platform == .medium {
                  Text("Public").tag(PostVisibility.publicPost)
                  Text("Unlisted").tag(PostVisibility.unlisted)
                  Text("Medium Draft").tag(PostVisibility.privatePost)
                } else {
                  ForEach(PostVisibility.allCases) { v in Text(v.displayName).tag(v) }
                }
              }
              .frame(width: 150)
            }
          }

          if comp.isLockedAfterPublish {
            HStack {
              Label("Published · Revision \(comp.revisionNumber)", systemImage: "checkmark.seal.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.green)
              Spacer()
              if let url = manualURL {
                Link("Open Post", destination: url)
              }
            }
          }

          if comp.isManual {
            Label("Copy the caption or export the post with its media.", systemImage: "square.and.arrow.up")
              .font(.callout).foregroundStyle(.secondary)
          } else {
            HStack {
              Picker("Account", selection: Binding(
                get: { account?.id },
                set: { newID in
                  if comp.platform == .x {
                    directXAccounts[comp.id] = newID
                    guard newID != nil else { return }
                  } else if comp.supportsBrowser {
                    if newID == nil {
                      browserModeCompositions.insert(comp.id)
                      if comp.accountID != nil {
                        comp.prepareForEdit()
                        comp.accountID = nil
                        try? studio.context.save()
                      }
                      return
                    } else {
                      browserModeCompositions.remove(comp.id)
                    }
                  }
                  if let newID { selectAccount(newID, for: comp) }
                }
              )) {
                if comp.supportsBrowser {
                  Text("Web browser").tag(nil as UUID?)
                } else if account == nil {
                  Text(platformAccounts.isEmpty ? "No connected account" : "Choose account…").tag(nil as UUID?)
                }
                ForEach(platformAccounts) { acct in
                  Text(comp.platform == .x ? "\(acct.accountLabel) · Metered API" : acct.accountLabel).tag(Optional(acct.id))
                }
              }
              .disabled(platformAccounts.isEmpty || comp.publishURL != nil)
              .help(account?.accountLabel ?? (comp.supportsBrowser ? "Share in your browser without connecting an API account" : "Choose a publishing account"))
              if platformAccounts.isEmpty && comp.publishURL == nil {
                Button("Connect…") { studio.selectedDestination = .accounts }
              }
            }
          }

          if usesBrowser(comp) {
            if comp.publishURL == nil, comp.platform == .x, let id = comp.accountID, let preferred = platformAccounts.first(where: { $0.id == id }) {
              Button("Use \(preferred.accountLabel) · Metered API") {
                directXAccounts[comp.id] = preferred.id
              }
            }
            if !comp.isLockedAfterPublish {
              Text(browserShareHelperNote(for: comp))
                .font(.callout)
                .foregroundStyle(.secondary)
            }
          } else if let account {
            HStack(spacing: 14) {
              Label("Publish: \(account.publishingPermission.displayName)",
                    systemImage: account.publishingPermission.canDirectPublish ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(account.publishingPermission.canDirectPublish ? .green : .orange)
              Label("Analytics: \(account.analyticsPermission.displayName)",
                    systemImage: account.analyticsPermission.canCollectAnalytics ? "checkmark.circle.fill" : "minus.circle")
                .font(.caption)
                .foregroundStyle(account.analyticsPermission.canCollectAnalytics ? .green : .secondary)
            }
          }

          // Partial Publication Recovery Banner (matches Section 8 partial publication mockup)
          if let attempt = latestAttempt {
            let pending = [.uploading, .processing, .needsVerification].contains(attempt.state)
            let current = attempt.state != .published || comp.isLockedAfterPublish
            if pending || (current && manualURL == nil) {
              attemptStatusCard(attempt: attempt, composition: comp, account: account)
            }
          }

          // Validation issues
          ForEach(issues) { issue in
            HStack(spacing: 8) {
              Image(systemName: issue.severity == .blocker ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(issue.severity == .blocker ? .red : .orange)
              Text(issue.message)
                .font(.caption)
              Spacer()
              if issue.code == "video_required" {
                Button("Compose Video") { showComposeVideoSheet = true }
                  .buttonStyle(.bordered)
                  .controlSize(.small)
              } else if issue.code == "auth" {
                Button("Reconnect") { studio.selectedDestination = .accounts }
                  .buttonStyle(.bordered)
                  .controlSize(.small)
              }
            }
            .padding(10)
            .background((issue.severity == .blocker ? Color.red : Color.orange).opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
          }

          CaptionRewriteToolbar(composition: comp)
            .id(comp.id)

          if comp.platform == .flowcyBlog {
            BlogOptions(composition: comp)
          }

          if comp.platform.usesTitle {
            VStack(alignment: .leading, spacing: 6) {
              let titleLimit = comp.platform == .flowcyBlog ? 240 : 100
              HStack {
                Text("Title").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(comp.title.count) / \(titleLimit)")
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(comp.title.count > titleLimit ? .red : .secondary)
                if let sources { sourceButton(.title, for: comp, sources: sources) }
              }
              TextField(
                comp.platform == .flowcyBlog ? "Blog title" : comp.platform == .medium ? "Medium story title" : "YouTube video title",
                text: Binding(
                  get: { comp.title },
                  set: { comp.prepareForEdit(); comp.title = $0; try? studio.context.save() }
                )
              )
              .textFieldStyle(.roundedBorder)
            }
          }

          if comp.platform == .medium {
            VStack(alignment: .leading, spacing: 6) {
              let tags = MediumPublishingConnector.normalizedTags(from: comp.hashtags)
              HStack {
                Text("Tags (up to 5)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(tags.count) / 5 tags")
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(tags.count > 5 ? .orange : .secondary)
              }
              TextField("swift, productivity, writing", text: Binding(
                get: { comp.hashtagsRaw },
                set: { comp.prepareForEdit(); comp.hashtagsRaw = $0; try? studio.context.save() }
              ))
              .textFieldStyle(.roundedBorder)
            }
          }

          // Caption editor
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text(comp.platform.textLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              Spacer()
              if !composedPreviewText(for: comp).isEmpty {
                Button {
                  let text = composedPreviewText(for: comp)
                  NSPasteboard.general.clearContents()
                  NSPasteboard.general.setString(text, forType: .string)
                  studio.showOverlay("Caption copied", symbol: "doc.on.doc")
                } label: {
                  Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
              }
              if let limit = studio.rewriteWordLimit(for: comp) {
                let count = RewriteWordLimit.count(comp.caption)
                Text("\(count) / \(limit) words")
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(count > limit ? .orange : .secondary)
                  .help("Word limit for Rewrite")
              }
              if let limit = comp.captionLimit {
                let count = comp.platform == .custom ? composedPreviewText(for: comp).count : comp.outputCaption.count
                Text("\(count) / \(limit)")
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(count > limit ? .red : .secondary)
              }
              if let sources { sourceButton(.text, for: comp, sources: sources) }
            }

            TextEditor(text: Binding(
              get: { comp.caption },
              set: { comp.prepareForEdit(); comp.caption = $0; try? studio.context.save() }
            ))
            .font(.body)
            .frame(minHeight: 150)
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))

            referenceOptions(for: comp)
          }

          // Attached media, in publishing order
          VStack(alignment: .leading, spacing: 8) {
            let attached = studio.attachedMedia(for: comp)
            HStack {
              Text("Media")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              Spacer()
              Button("Compose Video") { showComposeVideoSheet = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
              Button("Choose Media…", systemImage: "photo.on.rectangle") { showMediaSheet = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if attached.isEmpty {
              Button { showMediaSheet = true } label: {
                Text("Choose media from this run or your library")
                  .font(.callout)
                  .foregroundStyle(.secondary)
                  .frame(maxWidth: .infinity, minHeight: 72)
                  .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            } else {
              AttachedMediaStrip(assets: attached, source: { mediaSource($0, sources: sources) },
                                 preview: { previewVideo = $0 }, reorder: { ids in
                comp.prepareForEdit()
                comp.mediaAssetIDs = ids
                try? studio.context.save()
                studio.reloadAll()
              }, actions: mediaActions)
            }
          }
        }
        .padding(20)
      }
    } else {
      ContentUnavailableView("Select a Destination", systemImage: "square.and.pencil")
    }
  }

  private func sourceButton(_ field: PostTextField, for comp: PlatformComposition,
                            sources: (plan: PostPlan, outputs: RunOutputs)) -> some View {
    let step = studio.postSource(of: field, in: comp, plan: sources.plan)
      .flatMap { sources.outputs.text(of: $0.id) == nil ? nil : $0 }
    let current = field == .title ? comp.title : comp.caption
    let edited = step.map { studio.postText(from: $0, for: field, of: comp, sources: sources) != current } ?? false
    return PostSourceButton(step: step, edited: edited) { choosingText = field }
  }

  /// Generated files share generic names, so name the step that made them.
  private func mediaSource(_ asset: MediaAsset, sources: (plan: PostPlan, outputs: RunOutputs)?) -> String {
    guard let outputs = sources?.outputs, asset.runID == outputs.run.id else { return asset.title }
    return outputs.steps.first { outputs.media(madeBy: $0.id, kinds: [asset.id: asset.kind]).contains(asset.id) }?
      .displayLabel ?? asset.title
  }

  private func attemptStatusCard(attempt: PublicationAttempt, composition: PlatformComposition, account: PublishingAccount?) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label(attempt.state.displayName, systemImage: attempt.state.symbolName)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(attemptColor(attempt.state))
        Spacer()
        if let urlStr = attempt.remotePostURL, let url = URL(string: urlStr), attempt.state == .published {
          Link("Open \(attempt.platform.displayName) Post", destination: url)
            .font(.caption.weight(.medium))
        }
      }
      if let err = attempt.errorMessage {
        Text(err).font(.caption).foregroundStyle(.secondary)
      }
      HStack(spacing: 8) {
        if account != nil && [.processing, .needsVerification, .uploading].contains(attempt.state) {
          Button("Check \(attempt.platform.displayName) Status") {
            guard let account else { return }
            Task {
              let attached = studio.attachedMedia(for: composition)
              studio.showOverlay("Checking publication…", symbol: "arrow.clockwise", isWorking: true)
              do {
                _ = try await studio.publishingService.verifyAttempt(
                  attempt,
                  composition: composition,
                  mediaAssets: attached,
                  account: account,
                  workflowName: studio.activeRun?.workflowName ?? "Flow",
                  workflowVersionNumber: studio.activeRun?.workflowVersionNumber ?? 1
                )
                studio.showOverlay(attempt.errorMessage ?? attempt.state.displayName, symbol: attempt.state.symbolName,
                                   isError: attempt.state == .rejected)
              } catch {
                studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
              }
              studio.reloadAll()
            }
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }
        if !usesBrowser(composition) && attempt.state == .authorizationExpired {
          Button("Reconnect \(attempt.platform.displayName)") {
            studio.selectedDestination = .accounts
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
        }
        if account != nil && attempt.state == .rejected {
          Button("Retry \(attempt.platform.displayName)") {
            guard let account else { return }
            Task {
              let attached = studio.attachedMedia(for: composition)
              _ = try? await studio.publishingService.retryRejectedAttempt(
                attempt,
                composition: composition,
                mediaAssets: attached,
                account: account,
                workflowName: studio.activeRun?.workflowName ?? "Flow",
                workflowVersionNumber: studio.activeRun?.workflowVersionNumber ?? 1,
                storageHealth: studio.storageHealth
              )
              studio.reloadAll()
            }
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
        }
      }
    }
    .padding(12)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(attemptColor(attempt.state).opacity(0.45)))
  }

  // MARK: - Right: Realistic Destination Preview + Batch Checks

  private var previewAndChecksColumn: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Text("PREVIEW")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)

        if let comp = selectedComposition {
          let account = accountFor(comp)
          let attached = studio.attachedMedia(for: comp)
          destinationPreviewCard(composition: comp, account: account, media: attached)
        }

        Divider()

        VStack(alignment: .leading, spacing: 8) {
          Text("BATCH CHECKS")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

          ForEach(activeCompositions) { comp in
            let blocker = comp.isLockedAfterPublish ? nil : issuesFor(comp).first { $0.severity == .blocker }
            let status = comp.isLockedAfterPublish ? "published" : "ready"
            HStack(alignment: .top, spacing: 8) {
              Image(systemName: blocker == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(blocker == nil ? .green : .orange)
                .font(.caption)
              VStack(alignment: .leading, spacing: 2) {
                Text(blocker.map { "\(comp.destinationName): \($0.suggestedAction ?? $0.message)" } ?? "\(comp.destinationName) \(status)")
                  .font(.caption.weight(.medium))
                if let blocker {
                  Text(blocker.message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
              }
            }
          }
        }
      }
      .padding(18)
    }
    .background(.background.secondary.opacity(0.45))
  }

  private func destinationPreviewCard(composition: PlatformComposition, account: PublishingAccount?, media: [MediaAsset]) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Circle()
          .fill(Color.accentColor.opacity(0.2))
          .frame(width: 28, height: 28)
          .overlay(Image(systemName: composition.destinationSymbol).font(.caption).foregroundStyle(Color.accentColor))
        VStack(alignment: .leading, spacing: 1) {
          Text(composition.isManual || usesBrowser(composition) ? composition.destinationName : account?.displayName ?? "Choose account")
            .font(.caption.weight(.semibold))
          Text(composition.isManual ? "Manual post" : usesBrowser(composition) ? "Browser account" : "\(account?.handle ?? composition.platform.displayName) · \(composition.visibility.displayName)")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        Spacer()
      }

      if composition.platform.usesTitle && !composition.title.isEmpty {
        Text(composition.title)
          .font(.subheadline.weight(.semibold))
      }

      let caption = composedPreviewText(for: composition)
      Text(caption.trimmed.isEmpty ? "Your platform preview updates live as you type." : caption)
        .font(.callout)
        .lineLimit(8)

      if let first = media.first {
        previewMediaTile(first, height: 130)
        if media.count > 1 {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(media.dropFirst()) { asset in
                previewMediaTile(asset, height: 52, width: 68)
              }
            }
          }
          Text("+\(media.count - 1) more item\(media.count - 1 == 1 ? "" : "s") in carousel")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        if usesBrowser(composition) {
          Label("Right-click media to copy & paste on \(composition.destinationName)", systemImage: "doc.on.doc")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(14)
    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
  }

  private func previewMediaTile(_ asset: MediaAsset, height: CGFloat, width: CGFloat? = nil) -> some View {
    ZStack {
      RoundedRectangle(cornerRadius: 8)
        .fill(Color.secondary.opacity(0.14))
        .frame(width: width, height: height)
      if asset.kind.isVideoCompatible {
        VideoThumbnail(asset: asset, style: width == nil ? .composer : .compact) {
          previewVideo = asset
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
      } else if asset.kind == .image, let nsImg = NSImage(contentsOf: asset.localURL()) {
        Image(nsImage: nsImg)
          .resizable()
          .scaledToFill()
          .frame(width: width, height: height)
          .clipped()
          .clipShape(RoundedRectangle(cornerRadius: 8))
      } else {
        VStack(spacing: 4) {
          Image(systemName: asset.kind.symbolName)
            .font(width == nil ? .title2 : .callout)
            .foregroundStyle(Color.accentColor)
          if width == nil {
            Text(asset.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        .padding(.horizontal, 6)
      }
    }
    .contentShape(RoundedRectangle(cornerRadius: 8))
    .contextMenu { mediaActions(asset) }
  }

  @ViewBuilder
  private func mediaActions(_ asset: MediaAsset) -> some View {
    if asset.kind.isVideoCompatible {
      Button("Preview Video", systemImage: "play") { previewVideo = asset }
        .disabled(!asset.fileExists())
      Button("Save to Desktop", systemImage: "square.and.arrow.down") {
        studio.saveVideoToDesktop(asset)
      }
      .disabled(!asset.fileExists())
      Divider()
    }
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

  // MARK: - Footer

  private func shareInBrowser(_ plan: BrowserSharePlan, for comp: PlatformComposition) {
    if plan.copiesTextToClipboard && !plan.composedText.isEmpty {
      NSPasteboard.general.clearContents()
      guard NSPasteboard.general.setString(plan.composedText, forType: .string) else {
        studio.showOverlay("Couldn’t copy the caption. Try again.", symbol: "exclamationmark.triangle", isError: true)
        return
      }
    }
    guard NSWorkspace.shared.open(plan.url) else {
      studio.showOverlay("Couldn’t open \(comp.destinationName) in your browser", symbol: "exclamationmark.triangle", isError: true)
      return
    }
    linkTarget = comp
    studio.showOverlay(plan.openedMessage, symbol: "safari")
  }

  private var footerActionBar: some View {
    let selected = directCompositions.filter(\.selectedForPublish)
    return HStack(spacing: 10) {
      if let comp = selectedComposition {
        Button("Export \(comp.destinationName)") {
          exportComposition(comp)
        }
        .buttonStyle(.bordered)

        Button("Attach Live URL…") {
          linkTarget = comp
        }
        .buttonStyle(.borderless)
        .font(.callout)
      }

      Spacer()

      if let comp = selectedComposition, usesBrowser(comp) {
        let attached = studio.attachedMedia(for: comp)
        let plan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(comp), hasMedia: !attached.isEmpty)
        Button {
          if let plan { shareInBrowser(plan, for: comp) }
        } label: {
          let copyAndOpen = comp.publishURL != nil || comp.platform == .medium || (comp.platform == .x && plan?.copiesTextToClipboard == true)
          Label(copyAndOpen ? "Copy & Open \(comp.destinationName)" : "Share to \(comp.destinationName)", systemImage: "arrow.up.right.square")
            .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(plan == nil)
      }

      if !selected.isEmpty || (selectedComposition?.isManual != true && selectedComposition.map(usesBrowser) != true) {
        Button {
          showPublishConfirmSheet = true
        } label: {
          Label("Review & Publish (\(selected.count))", systemImage: "paperplane.fill")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(selected.isEmpty || !studio.storageHealth.isPersistent)
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 12)
    .background(.bar)
  }

  @ViewBuilder
  private func referenceOptions(for comp: PlatformComposition) -> some View {
    let list = studio.drafts.first { $0.id == comp.draftID }?.referenceListForPost
    if list != nil || comp.referenceList != nil {
      HStack {
        Toggle("Include References", isOn: Binding(
          get: { comp.referenceList != nil },
          set: { setReferences($0 ? list : nil, for: comp) }
        ))
        .toggleStyle(.checkbox)
        .help("Append source titles and web addresses to this post. Quotes and notes stay private.")
        if let list, let saved = comp.referenceList, saved != list {
          Button("Update from Draft") { setReferences(list, for: comp) }
            .controlSize(.small)
        }
      }
    }
  }

  private func setReferences(_ list: String?, for comp: PlatformComposition) {
    comp.prepareForEdit()
    comp.referenceList = list
    do {
      try studio.context.save()
      studio.showOverlay(list == nil ? "References excluded" : "References included", symbol: "quote.opening")
    } catch {
      studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
    }
  }

  private func exportComposition(_ comp: PlatformComposition) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = "Export Here"
    NSApp.activate()
    guard panel.runModal() == .OK, let folder = panel.url else { return }
    let attached = studio.attachedMedia(for: comp)
    do {
      let exported = try studio.publishingService.exportForManualPublication(
        composition: comp,
        mediaAssets: attached,
        destinationFolder: folder
      )
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(comp.outputCaption, forType: .string)
      studio.showOverlay("Exported to \(exported.lastPathComponent) & copied caption (not marked published)", symbol: "square.and.arrow.up")
    } catch {
      studio.showOverlay("Export failed: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
    }
  }

  private func manualPostURL(for comp: PlatformComposition) -> URL? {
    guard comp.isLockedAfterPublish, let hash = comp.approvedContentHash else { return nil }
    let receipt = studio.publishedPosts.first {
      $0.compositionID == comp.id && $0.attemptID == nil && $0.approvedContentHash == hash
    }
    return receipt.flatMap { BrowserSharePlan.browserURL($0.publishedURL) }
  }

  private func accountFor(_ comp: PlatformComposition) -> PublishingAccount? {
    if comp.platform == .custom || comp.publishURL != nil { return nil }
    if comp.platform == .x {
      guard let id = directXAccounts[comp.id] else { return nil }
      return studio.accounts.first { $0.platform == .x && $0.id == id }
    }
    if comp.supportsBrowser && browserModeCompositions.contains(comp.id) {
      return nil
    }
    return studio.accounts.publishingAccount(for: comp.platform, id: comp.accountID)
  }

  private func selectAccount(_ id: UUID, for comp: PlatformComposition) {
    guard comp.accountID != id else { return }
    comp.prepareForEdit()
    comp.accountID = id
    try? studio.context.save()
  }

  private func composedPreviewText(for comp: PlatformComposition) -> String {
    let snap = PlatformCompositionSnapshot(comp)
    if comp.platform == .custom || comp.publishURL != nil { return BrowserSharePlan.composedText(for: snap) }
    switch comp.platform {
    case .x: return XPublishingConnector.composedText(for: snap)
    case .threads: return ThreadsPublishingConnector.composedText(for: snap)
    case .linkedin: return LinkedInPublishingConnector.composedText(for: snap)
    case .facebook: return FacebookPublishingConnector.composedText(for: snap)
    case .instagram: return InstagramPublishingConnector.composedText(for: snap)
    case .medium: return MediumPublishingConnector.composedText(for: snap)
    default: return snap.caption
    }
  }

  private func browserShareHelperNote(for comp: PlatformComposition) -> String {
    let attached = studio.attachedMedia(for: comp)
    if let plan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(comp), hasMedia: !attached.isEmpty) {
      return plan.helperNote
    }
    if comp.platform == .custom, let limit = comp.captionLimit, composedPreviewText(for: comp).count > limit {
      return "Browser sharing is available once the caption fits."
    }
    if comp.publishURL != nil { return "Invalid publishing URL. Edit this destination in Flows." }
    switch comp.platform {
    case .x:
      return "Share to X opens your caption in the browser. Right-click any media to copy and paste it into X."
    case .threads:
      return "Share to Threads opens your caption in the browser via Threads Web Intents. Right-click any media to copy and paste it into Threads."
    case .linkedin:
      return "Share to LinkedIn opens the post composer in your browser with your caption (and copies it to your clipboard as backup). Right-click any media to copy and paste it into LinkedIn."
    case .facebook:
      return "Facebook doesn’t support prefilling post text via URL. Share to Facebook copies your caption and opens Facebook in your browser so you can paste and post. Right-click any media to copy and paste it."
    case .instagram:
      return "Instagram doesn’t support prefilling captions via URL. Share to Instagram copies your caption and opens Instagram in your browser — click Create, add your media, and paste."
    case .medium:
      return "Share to Medium copies your Markdown story and opens Medium’s story editor in your browser so you can paste and publish."
    default:
      return "Share in your browser without connecting an API account."
    }
  }

  private func issuesFor(_ comp: PlatformComposition) -> [CompositionValidationIssue] {
    let attached = studio.attachedMedia(for: comp)
    return studio.publishingService.validate(
      composition: comp,
      mediaAssets: attached,
      account: accountFor(comp),
      forBrowserShare: usesBrowser(comp)
    )
  }

  private var batchStatusSummary: String {
    var published = 0
    var ready = 0
    var needAction = 0
    for comp in activeCompositions {
      if comp.isLockedAfterPublish {
        published += 1
      } else if issuesFor(comp).contains(where: { $0.severity == .blocker }) {
        needAction += 1
      } else {
        ready += 1
      }
    }
    var parts: [String] = []
    if published > 0 { parts.append("\(published) published") }
    if ready > 0 || published == 0 { parts.append("\(ready) ready") }
    if needAction > 0 || published == 0 { parts.append("\(needAction) need action") }
    return parts.joined(separator: " · ")
  }

  private func attemptColor(_ state: PublicationState) -> Color {
    switch state {
    case .published: .green
    case .ready: .secondary
    case .uploading, .processing: .blue
    case .needsVerification, .authorizationExpired: .orange
    case .rejected: .red
    }
  }

  private func seedQuickCompositionsFromActiveDraft() {
    guard let draft = studio.activeDraft, studio.activeRun == nil else { return }
    let platforms: [PublishingPlatform] = [.x, .youtube, .tiktok]
    for platform in platforms {
      let baseCaption = draft.textMarkdown.trimmed.isEmpty
        ? "Today we're launching FineText flows across platforms."
        : PlatformFormattingPolicy.normalizeOutput(draft.textMarkdown, for: platform.textFormat)
      let comp = PlatformComposition(
        draftID: draft.id,
        platform: platform,
        title: platform == .youtube ? draft.displayTitle : "",
        caption: baseCaption
      )
      comp.selectedForPublish = (platform == .x)
      comp.accountID = studio.accounts.publishingAccount(for: platform, id: nil)?.id
      studio.context.insert(comp)
    }
    try? studio.context.save()
    studio.reloadAll()
    studio.showOverlay("Created sample posts for this draft", symbol: "paperplane")
  }
}

/// Full-height macOS sheet summarizing ONLY eligible selected posts and explicitly stating why others are excluded.
struct PublishConfirmationSheet: View {
  @Environment(\.dismiss) private var dismiss
  let compositions: [PlatformComposition]
  let accounts: [PublishingAccount]
  let mediaAssets: [MediaAsset]
  let publishingService: PublishingService
  let onConfirm: ([(composition: PlatformComposition, accountID: UUID)]) -> Void
  @State private var choices: [UUID: UUID]

  init(
    compositions: [PlatformComposition],
    accounts: [PublishingAccount],
    mediaAssets: [MediaAsset],
    publishingService: PublishingService,
    initialChoices: [UUID: UUID] = [:],
    onConfirm: @escaping ([(composition: PlatformComposition, accountID: UUID)]) -> Void
  ) {
    self.compositions = compositions
    self.accounts = accounts
    self.mediaAssets = mediaAssets
    self.publishingService = publishingService
    _choices = State(initialValue: initialChoices)
    self.onConfirm = onConfirm
  }

  private struct Destination: Identifiable {
    let composition: PlatformComposition
    let account: PublishingAccount?
    let blocker: String?
    var id: UUID { composition.id }
  }

  private var destinations: [Destination] {
    compositions.filter(\.selectedForPublish).map { comp in
      let account = accounts.publishingAccount(for: comp.platform, id: choices[comp.id] ?? comp.accountID)
      let attached = comp.mediaAssetIDs.compactMap { id in mediaAssets.first { $0.id == id } }
      let blocker = publishingService.validate(composition: comp, mediaAssets: attached, account: account)
        .first { $0.severity == .blocker }
      return Destination(composition: comp, account: account, blocker: blocker?.message)
    }
  }

  var body: some View {
    let rows = destinations
    let eligible = rows.compactMap { row -> (PlatformComposition, UUID)? in
      guard let account = row.account, row.blocker == nil else { return nil }
      return (row.composition, account.id)
    }
    VStack(spacing: 0) {
      HStack {
        Text("Confirm Publishing").font(.headline)
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(18)
      Divider()
      Form {
        ForEach(rows) { row in
          let comp = row.composition
          let options = accounts.filter { $0.platform == comp.platform }
          Section {
            Picker(selection: Binding(
              get: { row.account?.id },
              set: { choices[comp.id] = $0 }
            )) {
              if row.account == nil {
                Text(options.isEmpty ? "No connected account" : "Choose account…").tag(nil as UUID?)
              }
              ForEach(options) { account in
                Text(account.accountLabel).tag(Optional(account.id))
              }
            } label: {
              Label(comp.destinationName, systemImage: comp.destinationSymbol)
                .fontWeight(.semibold)
            }
            .disabled(options.isEmpty)
          } footer: {
            if let reason = row.blocker {
              Label("Excluded · \(reason)", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            } else {
              Text("\(comp.visibility.displayName) · \(comp.mediaAssetIDs.count) media")
              if row.account?.isSimulated == false && comp.platform != .flowcyBlog {
                PublishingRate(media: mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) })
              }
            }
          }
        }
      }
      .formStyle(.grouped)
      Divider()
      HStack {
        Text("Publishes immediately to the selected accounts.")
          .font(.callout)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Publish \(eligible.count) Post\(eligible.count == 1 ? "" : "s")") {
          onConfirm(eligible)
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .disabled(eligible.isEmpty)
        .keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(width: 540, height: min(610, 270 + CGFloat(max(0, rows.count - 1)) * 100))
  }
}

private struct CaptionRewriteToolbar: View {
  @Environment(StudioController.self) private var studio
  let composition: PlatformComposition
  @State private var presetID: String?
  @State private var toneRaw: String?
  @State private var rewriting = false
  @State private var history: RewriteHistory?
  @State private var finalText: String?

  var body: some View {
    let presets = studio.workspace.rewritePresets(for: composition.platform,
                                                  presetID: presetID ?? composition.lastPresetID, custom: composition.customPlatform)
    HStack(spacing: 8) {
      Text("Rewrite")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
      RewritePresetPickers(presets: presets, shared: false, selectPreset: { selection in
        // Keep the counter in sync with the chosen format, even for manual edits.
        if composition.platform == .custom {
          toneRaw = nil
          composition.rewriteTone = nil
        }
        if composition.platform == .custom || (composition.platform == .x && composition.publishURL == nil) {
          composition.lastPresetID = selection
          try? studio.context.save()
        } else {
          presetID = selection
        }
      }, toneRaw: $toneRaw)
        .labelsHidden()
        .frame(maxWidth: 190)
        .disabled(rewriting)
      Button("Run") {
        guard let selected = presets.selected else { return }
        let tone = toneRaw.flatMap(Tone.init(rawValue:))
        rewriting = true
        history = nil
        finalText = nil
        Task {
          finalText = await studio.applyRewritePreset(to: composition, presetID: selected.id, tone: tone) { history = $0 }
          rewriting = false
        }
      }
      .onAppear { toneRaw = composition.rewriteTone }
      .disabled(presets.selected == nil || rewriting)
      .buttonStyle(.bordered)
      if let history {
        RewriteHistoryButton(history: history, finalText: finalText ?? "")
          .labelStyle(.iconOnly)
          .help("Compare rewrite attempts")
      }
    }
  }
}
