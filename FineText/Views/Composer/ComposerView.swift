import AppKit
import SwiftUI

/// Step 5 & 6: Three-column platform composer with per-destination editable captions, shared media tray,
/// platform-native previews, validation checks, export fallback, and explicit Publish Confirmation sheet.
struct ComposerView: View {
  @Environment(StudioController.self) private var studio
  @State private var selectedCompositionID: UUID?
  @State private var showPublishConfirmSheet = false
  @State private var previewVideo: MediaAsset?
  @State private var showComposeVideoSheet = false
  @State private var showAttachLiveURLSheet = false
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
    activeCompositions.filter { !usesBrowser($0) }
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
      selectedCompositionID = ids.first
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
    .sheet(isPresented: $showAttachLiveURLSheet) {
      if let comp = selectedComposition {
        AttachLivePostSheet(destination: comp.destinationName) { url, remoteID in
          let account = accountFor(comp)
          _ = studio.publishingService.attachLivePostURL(
            url: url,
            remotePostID: remoteID,
            for: comp,
            account: account,
            workflowName: studio.activeRun?.workflowName ?? "Manual Export",
            workflowVersionNumber: studio.activeRun?.workflowVersionNumber ?? 1
          )
          studio.reloadAll()
          studio.showOverlay("Attached live post URL to Published history", symbol: "link.badge.plus")
        }
      }
    }
  }

  private var headerBar: some View {
    let summary = batchStatusSummary
    return HStack(spacing: 12) {
      Text("Compose posts")
        .font(.headline)
      if let run = studio.activeRun {
        Text("· \(run.workflowName) v\(run.workflowVersionNumber)")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Text("\(summary.ready) ready · \(summary.needAction) need action")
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
        Text("Run a flow from the editor or create sample posts for this draft.")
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
          if usesBrowser(comp) {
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
              Image(systemName: comp.platform.symbolName)
                .font(.caption)
              Text(comp.destinationName)
                .font(.callout.weight(.semibold))
            }
            if let account {
              Text(account.accountLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let attempt = latestAttempt {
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
              Text(usesBrowser(comp) ? "Share in browser" : "Direct · Ready")
                .font(.caption2)
                .foregroundStyle(.green)
            }
          }
        }
        .padding(.vertical, 4)
        .tag(comp.id)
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

      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          // Account, Audience, and Independent Permission Badges
          HStack(spacing: 12) {
            Label(comp.destinationName, systemImage: comp.platform.symbolName)
              .font(.title3.weight(.semibold))

            Spacer()
            if !usesBrowser(comp) {
              Picker("Audience", selection: Binding(
                get: { comp.visibility },
                set: { val in
                  comp.prepareForEdit()
                  comp.visibility = val
                  try? studio.context.save()
                  studio.reloadAll()
                }
              )) {
                ForEach(PostVisibility.allCases) { v in Text(v.displayName).tag(v) }
              }
              .frame(width: 140)
            }
          }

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

          if usesBrowser(comp) {
            if comp.publishURL == nil, comp.platform == .x, let id = comp.accountID, let preferred = platformAccounts.first(where: { $0.id == id }) {
              Button("Use \(preferred.accountLabel) · Metered API") {
                directXAccounts[comp.id] = preferred.id
              }
            }
            Text(browserShareHelperNote(for: comp))
              .font(.callout)
              .foregroundStyle(.secondary)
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
              if comp.isLockedAfterPublish && latestAttempt?.state == .published {
                Label("Published rev \(comp.revisionNumber)", systemImage: "lock.fill")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }

          // Partial Publication Recovery Banner (matches Section 8 partial publication mockup)
          if let attempt = latestAttempt {
            attemptStatusCard(attempt: attempt, composition: comp, account: account)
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

          // Title field for video platforms
          if comp.platform == .youtube {
            VStack(alignment: .leading, spacing: 4) {
              Text("Video Title").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
              TextField("YouTube video title", text: Binding(
                get: { comp.title },
                set: { comp.prepareForEdit(); comp.title = $0; try? studio.context.save() }
              ))
              .textFieldStyle(.roundedBorder)
            }
          }

          // Caption editor
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text(comp.platform == .youtube ? "Description" : "Caption")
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
                Text("\(comp.caption.count) / \(limit)")
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(comp.caption.count > limit ? .red : .secondary)
              }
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
          }

          // Media from this run & library
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("MEDIA FROM THIS RUN")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              Spacer()
              Button("Compose Video") { showComposeVideoSheet = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
              Button {
                studio.importMediaFile()
              } label: {
                Label("Import Media", systemImage: "plus")
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }

            if studio.mediaAssets.isEmpty {
              Text("No generated or imported media yet. Import media or generate assets via a flow.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            } else {
              FlowWrapMediaTray(
                assets: studio.mediaAssets,
                attachedIDs: comp.mediaAssetIDs,
                allCompositions: activeCompositions,
                mediaActions: mediaActions
              ) { asset in
                comp.prepareForEdit()
                var ids = comp.mediaAssetIDs
                if ids.contains(asset.id) {
                  ids.removeAll { $0 == asset.id }
                } else {
                  ids.append(asset.id)
                }
                comp.mediaAssetIDs = ids
                try? studio.context.save()
                studio.reloadAll()
              }
            }
          }
        }
        .padding(20)
      }
    } else {
      ContentUnavailableView("Select a Destination", systemImage: "square.and.pencil")
    }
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
        if account != nil && (attempt.state == .processing || attempt.state == .needsVerification) {
          Button("Check \(attempt.platform.displayName) Status") {
            guard let account else { return }
            Task {
              let attached = studio.mediaAssets.filter { composition.mediaAssetIDs.contains($0.id) }
              _ = try? await studio.publishingService.verifyAttempt(
                attempt,
                composition: composition,
                mediaAssets: attached,
                account: account,
                workflowName: studio.activeRun?.workflowName ?? "Flow",
                workflowVersionNumber: studio.activeRun?.workflowVersionNumber ?? 1
              )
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
              let attached = studio.mediaAssets.filter { composition.mediaAssetIDs.contains($0.id) }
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
          let attached = studio.mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) }
          destinationPreviewCard(composition: comp, account: account, media: attached)
        }

        Divider()

        VStack(alignment: .leading, spacing: 8) {
          Text("BATCH CHECKS")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)

          ForEach(activeCompositions) { comp in
            let issues = issuesFor(comp)
            let blocker = issues.first(where: { $0.severity == .blocker })
            HStack(alignment: .top, spacing: 8) {
              Image(systemName: blocker == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(blocker == nil ? .green : .orange)
                .font(.caption)
              VStack(alignment: .leading, spacing: 2) {
                Text(blocker == nil ? "\(comp.destinationName) ready" : "\(comp.destinationName): \(blocker!.suggestedAction ?? blocker!.message)")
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
          .overlay(Image(systemName: composition.platform.symbolName).font(.caption).foregroundStyle(Color.accentColor))
        VStack(alignment: .leading, spacing: 1) {
          Text(usesBrowser(composition) ? composition.destinationName : account?.displayName ?? "Choose account")
            .font(.caption.weight(.semibold))
          Text(usesBrowser(composition) ? "Browser account" : "\(account?.handle ?? composition.platform.displayName) · \(composition.visibility.displayName)")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        Spacer()
      }

      if composition.platform == .youtube && !composition.title.isEmpty {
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
          Label("Right-click media to copy & paste on \(composition.platform.displayName)", systemImage: "doc.on.doc")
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

  private var footerActionBar: some View {
    let selected = directCompositions.filter(\.selectedForPublish)
    return HStack(spacing: 10) {
      if let comp = selectedComposition {
        Button("Export \(comp.destinationName)") {
          exportComposition(comp)
        }
        .buttonStyle(.bordered)

        Button("Attach Live URL…") {
          showAttachLiveURLSheet = true
        }
        .buttonStyle(.borderless)
        .font(.callout)
      }

      Spacer()

      if let comp = selectedComposition, usesBrowser(comp) {
        let attached = studio.mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) }
        let plan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(comp), hasMedia: !attached.isEmpty)
        Button {
          guard let plan else { return }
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
          studio.showOverlay(plan.openedMessage, symbol: "safari")
        } label: {
          let copyAndOpen = comp.publishURL != nil || (comp.platform == .x && plan?.copiesTextToClipboard == true)
          Label(copyAndOpen ? "Copy & Open \(comp.destinationName)" : "Share to \(comp.destinationName)", systemImage: "arrow.up.right.square")
            .lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(plan == nil)
      }

      if !selected.isEmpty || selectedComposition.map(usesBrowser) != true {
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

  private func exportComposition(_ comp: PlatformComposition) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = "Export Here"
    NSApp.activate()
    guard panel.runModal() == .OK, let folder = panel.url else { return }
    let attached = studio.mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) }
    do {
      let exported = try studio.publishingService.exportForManualPublication(
        composition: comp,
        mediaAssets: attached,
        destinationFolder: folder
      )
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(comp.caption, forType: .string)
      studio.showOverlay("Exported to \(exported.lastPathComponent) & copied caption (not marked published)", symbol: "square.and.arrow.up")
    } catch {
      studio.showOverlay("Export failed: \(error.localizedDescription)", symbol: "xmark.octagon", isError: true)
    }
  }

  private func accountFor(_ comp: PlatformComposition) -> PublishingAccount? {
    if comp.publishURL != nil { return nil }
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
    if comp.publishURL != nil { return BrowserSharePlan.composedText(for: snap) }
    switch comp.platform {
    case .x: return XPublishingConnector.composedText(for: snap)
    case .threads: return ThreadsPublishingConnector.composedText(for: snap)
    case .linkedin: return LinkedInPublishingConnector.composedText(for: snap)
    case .facebook: return FacebookPublishingConnector.composedText(for: snap)
    case .instagram: return InstagramPublishingConnector.composedText(for: snap)
    default: return comp.caption
    }
  }

  private func browserShareHelperNote(for comp: PlatformComposition) -> String {
    let attached = studio.mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) }
    if let plan = BrowserSharePlan.make(for: PlatformCompositionSnapshot(comp), hasMedia: !attached.isEmpty) {
      return plan.helperNote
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
    default:
      return "Share in your browser without connecting an API account."
    }
  }

  private func issuesFor(_ comp: PlatformComposition) -> [CompositionValidationIssue] {
    let attached = studio.mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) }
    return studio.publishingService.validate(
      composition: comp,
      mediaAssets: attached,
      account: accountFor(comp),
      forBrowserShare: usesBrowser(comp)
    )
  }

  private var batchStatusSummary: (ready: Int, needAction: Int) {
    var ready = 0
    var needAction = 0
    for comp in activeCompositions {
      if issuesFor(comp).contains(where: { $0.severity == .blocker }) {
        needAction += 1
      } else {
        ready += 1
      }
    }
    return (ready, needAction)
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

struct FlowWrapMediaTray<Actions: View>: View {
  let assets: [MediaAsset]
  let attachedIDs: [UUID]
  let allCompositions: [PlatformComposition]
  let mediaActions: (MediaAsset) -> Actions
  let onToggle: (MediaAsset) -> Void

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
      ForEach(assets) { asset in
        let attached = attachedIDs.contains(asset.id)
        let usage = allCompositions.filter { $0.mediaAssetIDs.contains(asset.id) }.count
        Button {
          onToggle(asset)
        } label: {
          HStack(spacing: 6) {
            Image(systemName: attached ? "checkmark.circle.fill" : asset.kind.symbolName)
              .foregroundStyle(attached ? Color.accentColor : .secondary)
            Text(asset.title)
              .font(.caption)
              .lineLimit(1)
            Spacer(minLength: 2)
            if usage > 0 {
              Text("\(usage)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .background(attached ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(attached ? Color.accentColor : Color.secondary.opacity(0.25)))
        }
        .buttonStyle(.plain)
        .contextMenu {
          mediaActions(asset)
          Divider()
          Button {
            onToggle(asset)
          } label: {
            Label(attached ? "Remove from Post" : "Attach to Post", systemImage: attached ? "minus.circle" : "plus.circle")
          }
        }
      }
    }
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
      let attached = mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) }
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
              Label(comp.destinationName, systemImage: comp.platform.symbolName)
                .fontWeight(.semibold)
            }
            .disabled(options.isEmpty)
          } footer: {
            if let reason = row.blocker {
              Label("Excluded · \(reason)", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            } else {
              Text("\(comp.visibility.displayName) · \(comp.mediaAssetIDs.count) media\(comp.platform == .x ? " · Metered API" : "")")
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

struct AttachLivePostSheet: View {
  @Environment(\.dismiss) private var dismiss
  let destination: String
  let onAttach: (String, String) -> Void
  @State private var postURL = ""
  @State private var remoteID = ""

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Attach Live \(destination) Post")
          .font(.headline)
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(18)
      Divider()

      Form {
        TextField("Live Post URL", text: $postURL)
        TextField("Remote Post ID (optional)", text: $remoteID)
        Text("Exported posts are not marked as published automatically. Attach the live URL to enable analytics tracking where authorized.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .formStyle(.grouped)

      Divider()
      HStack {
        Spacer()
        Button("Attach & Track") {
          let resolvedID = remoteID.trimmed.isEmpty ? (URL(string: postURL)?.lastPathComponent ?? UUID().uuidString) : remoteID.trimmed
          onAttach(postURL.trimmed, resolvedID)
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .disabled(URL(string: postURL.trimmed) == nil)
      }
      .padding(16)
    }
    .frame(minWidth: 440, minHeight: 300)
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
                                                  presetID: presetID ?? composition.lastPresetID)
    HStack(spacing: 8) {
      Text("Rewrite")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
      RewritePresetPickers(presets: presets, shared: false, selectPreset: { selection in
        // X uses the selected format for manual captions even before a rewrite runs.
        if composition.platform == .x && composition.publishURL == nil {
          composition.lastPresetID = selection
          try? studio.context.save()
        } else {
          presetID = selection
        }
      }, toneRaw: $toneRaw)
        .labelsHidden()
        .frame(maxWidth: 190)
      Button("Run") {
        guard let selected = presets.selected else { return }
        let tone = toneRaw.flatMap(Tone.init(rawValue:)) ?? presets.defaultTone
        rewriting = true
        history = nil
        finalText = nil
        Task {
          finalText = await studio.applyRewritePreset(to: composition, presetID: selected.id, tone: tone) { history = $0 }
          rewriting = false
        }
      }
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
