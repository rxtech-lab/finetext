import AppKit
import SwiftUI

/// Step 5 & 6: Three-column platform composer with per-destination editable captions, shared media tray,
/// platform-native previews, validation checks, export fallback, and explicit Publish Confirmation sheet.
struct ComposerView: View {
  @Environment(StudioController.self) private var studio
  @Environment(Workspace.self) private var workspace
  @State private var selectedCompositionID: UUID?
  @State private var selectedPresetID: String = "x"
  @State private var selectedTone: Tone = .casual
  @State private var showPublishConfirmSheet = false
  @State private var showComposeVideoSheet = false
  @State private var showAttachLiveURLSheet = false

  private var activeCompositions: [PlatformComposition] {
    studio.compositions(for: studio.activeRun?.id)
  }

  private var selectedComposition: PlatformComposition? {
    if let id = selectedCompositionID {
      return activeCompositions.first { $0.id == id }
    }
    return activeCompositions.first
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
        compositions: activeCompositions,
        accounts: studio.accounts,
        mediaAssets: studio.mediaAssets,
        publishingService: studio.publishingService
      ) { eligible in
        Task { await studio.publishSelected(compositions: eligible) }
      }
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
        studio.showOverlay("Rendered video attached to \(selectedComposition?.platform.displayName ?? "post")", symbol: "film.stack")
      }
    }
    .sheet(isPresented: $showAttachLiveURLSheet) {
      if let comp = selectedComposition {
        AttachLivePostSheet(platform: comp.platform) { url, remoteID in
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
      } else if studio.activeRun != nil {
        Button("Open Flows") { studio.selectedDestination = .flows }
      } else {
        Button("Open in Editor") { studio.selectedDestination = .newText }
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
        let latestAttempt = studio.publishingService.fetchAttempts(for: comp.id).first
        let isBlocked = issues.contains { $0.severity == .blocker }

        HStack(alignment: .top, spacing: 8) {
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

          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
              Image(systemName: comp.platform.symbolName)
                .font(.caption)
              Text(comp.platform.displayName)
                .font(.callout.weight(.semibold))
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
              Text("Direct · Ready")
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
      let latestAttempt = studio.publishingService.fetchAttempts(for: comp.id).first
      let platformAccounts = studio.accounts.filter { $0.platform == comp.platform }

      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          // Account, Audience, and Independent Permission Badges
          HStack(spacing: 12) {
            Label(comp.platform.displayName, systemImage: comp.platform.symbolName)
              .font(.title3.weight(.semibold))

            Picker("Account", selection: Binding(
              get: { comp.accountID ?? platformAccounts.first?.id },
              set: { newID in
                comp.accountID = newID
                try? studio.context.save()
                studio.reloadAll()
              }
            )) {
              ForEach(platformAccounts) { acct in
                Text(acct.handle).tag(Optional(acct.id))
              }
            }
            .labelsHidden()
            .frame(maxWidth: 180)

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

            Spacer()
          }

          if let account {
            HStack(spacing: 14) {
              Label("Publish: \(account.publishingPermission.displayName)",
                    systemImage: account.publishingPermission.canDirectPublish ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(account.publishingPermission.canDirectPublish ? .green : .orange)
              Label("Analytics: \(account.analyticsPermission.displayName)",
                    systemImage: account.analyticsPermission.canCollectAnalytics ? "checkmark.circle.fill" : "minus.circle")
                .font(.caption)
                .foregroundStyle(account.analyticsPermission.canCollectAnalytics ? .green : .secondary)
              if comp.isLockedAfterPublish {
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

          // Platform Rewrite Preset toolbar (updates ONLY selected destination caption; leaves media intact!)
          HStack(spacing: 8) {
            Text("Rewrite")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
            Picker("Preset", selection: $selectedPresetID) {
              ForEach(workspace.presets.entries.prefix(12)) { entry in
                Text(entry.title).tag(entry.id)
              }
            }
            .labelsHidden()
            .frame(maxWidth: 190)

            Picker("Tone", selection: $selectedTone) {
              ForEach(Tone.allCases) { t in Text(t.title).tag(t) }
            }
            .labelsHidden()
            .frame(width: 120)

            Button("Run") {
              Task { await studio.applyRewritePreset(to: comp, presetID: selectedPresetID, tone: selectedTone) }
            }
            .buttonStyle(.bordered)
          }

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
              if let limit = comp.platform.characterLimit {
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
                allCompositions: activeCompositions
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
        if attempt.state == .processing || attempt.state == .needsVerification {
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
        if attempt.state == .authorizationExpired {
          Button("Reconnect \(attempt.platform.displayName)") {
            studio.selectedDestination = .accounts
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
        }
        if attempt.state == .rejected {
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
                Text(blocker == nil ? "\(comp.platform.displayName) ready" : "\(comp.platform.displayName): \(blocker!.suggestedAction ?? blocker!.message)")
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
          Text(account?.displayName ?? "FineText")
            .font(.caption.weight(.semibold))
          Text("\(account?.handle ?? "@finetext") · \(composition.visibility.displayName)")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        Spacer()
      }

      if composition.platform == .youtube && !composition.title.isEmpty {
        Text(composition.title)
          .font(.subheadline.weight(.semibold))
      }

      Text(composition.caption.trimmed.isEmpty ? "Your platform preview updates live as you type." : composition.caption)
        .font(.callout)
        .lineLimit(8)

      if let first = media.first {
        ZStack {
          RoundedRectangle(cornerRadius: 8)
            .fill(Color.secondary.opacity(0.14))
            .frame(height: 130)
          if first.kind == .image, let nsImg = NSImage(contentsOf: first.localURL()) {
            Image(nsImage: nsImg)
              .resizable()
              .scaledToFill()
              .frame(height: 130)
              .clipped()
              .clipShape(RoundedRectangle(cornerRadius: 8))
          } else {
            VStack(spacing: 4) {
              Image(systemName: first.kind.symbolName).font(.title2).foregroundStyle(Color.accentColor)
              Text(first.title).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
        if media.count > 1 {
          Text("+\(media.count - 1) more item\(media.count - 1 == 1 ? "" : "s") in carousel")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(14)
    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
  }

  // MARK: - Footer

  private var footerActionBar: some View {
    let eligibleSelected = activeCompositions.filter { comp in
      comp.selectedForPublish && !issuesFor(comp).contains { $0.severity == .blocker }
    }
    return HStack(spacing: 10) {
      if let comp = selectedComposition {
        Button("Export \(comp.platform.displayName)") {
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

      Button {
        showPublishConfirmSheet = true
      } label: {
        Label("Publish Selected (\(eligibleSelected.count))", systemImage: "paperplane.fill")
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .disabled(eligibleSelected.isEmpty || !studio.storageHealth.isPersistent)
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
    if let id = comp.accountID, let acct = studio.accounts.first(where: { $0.id == id }) {
      return acct
    }
    return studio.accounts.first { $0.platform == comp.platform }
  }

  private func issuesFor(_ comp: PlatformComposition) -> [CompositionValidationIssue] {
    let attached = studio.mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) }
    return studio.publishingService.validate(composition: comp, mediaAssets: attached, account: accountFor(comp))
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
      let comp = PlatformComposition(
        draftID: draft.id,
        platform: platform,
        title: platform == .youtube ? draft.displayTitle : "",
        caption: draft.originalText.trimmed.isEmpty ? "Today we're launching FineText flows across platforms." : draft.originalText
      )
      comp.selectedForPublish = (platform == .x)
      comp.accountID = studio.accounts.first(where: { $0.platform == platform })?.id
      studio.context.insert(comp)
    }
    try? studio.context.save()
    studio.reloadAll()
    studio.showOverlay("Created sample posts for this draft", symbol: "paperplane")
  }
}

struct FlowWrapMediaTray: View {
  let assets: [MediaAsset]
  let attachedIDs: [UUID]
  let allCompositions: [PlatformComposition]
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
  let onConfirm: ([PlatformComposition]) -> Void

  var body: some View {
    let selected = compositions.filter(\.selectedForPublish)
    var eligible: [(PlatformComposition, PublishingAccount)] = []
    var excluded: [(PlatformComposition, String)] = []

    for comp in selected {
      let account = accounts.first(where: { $0.id == comp.accountID }) ?? accounts.first(where: { $0.platform == comp.platform })
      let attached = mediaAssets.filter { comp.mediaAssetIDs.contains($0.id) }
      let blockers = publishingService.validate(composition: comp, mediaAssets: attached, account: account).filter { $0.severity == .blocker }
      if let account, blockers.isEmpty {
        eligible.append((comp, account))
      } else {
        excluded.append((comp, blockers.first?.message ?? "No connected account"))
      }
    }

    return VStack(spacing: 0) {
      HStack {
        Text("Publish \(eligible.count) post\(eligible.count == 1 ? "" : "s")?")
          .font(.headline)
        Spacer()
      }
      .padding(18)

      Divider()

      VStack(alignment: .leading, spacing: 14) {
        if !eligible.isEmpty {
          VStack(spacing: 8) {
            ForEach(eligible, id: \.0.id) { comp, account in
              HStack {
                Label(comp.platform.displayName, systemImage: comp.platform.symbolName)
                  .font(.callout.weight(.semibold))
                  .frame(width: 110, alignment: .leading)
                Text(account.handle).foregroundStyle(.secondary)
                Spacer()
                Text(comp.visibility.displayName).font(.caption).foregroundStyle(.secondary)
                Text("\(comp.mediaAssetIDs.count) media")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              .padding(10)
              .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            }
          }
        }

        if !excluded.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            Text("Excluded destinations")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.orange)
            ForEach(excluded, id: \.0.id) { comp, reason in
              Text("• \(comp.platform.displayName): \(reason)")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }

        Text("This will publish immediately to the confirmed accounts above.")
          .font(.callout)
          .foregroundStyle(.secondary)

        Spacer()
      }
      .padding(18)

      Divider()

      HStack {
        Spacer()
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("Publish \(eligible.count) Post\(eligible.count == 1 ? "" : "s")") {
          onConfirm(eligible.map(\.0))
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .disabled(eligible.isEmpty)
        .keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(minWidth: 480, minHeight: 380)
  }
}

struct AttachLivePostSheet: View {
  @Environment(\.dismiss) private var dismiss
  let platform: PublishingPlatform
  let onAttach: (String, String) -> Void
  @State private var postURL = ""
  @State private var remoteID = ""

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Attach Live \(platform.displayName) Post")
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
