import SwiftUI

struct NewTextView: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.openWindow) private var openWindow
  @State private var checkWriting = false
  @State private var showHistory = false
  @State private var editorController = RichDraftEditorController()
  @State private var references: ReferencesTarget?
  @State private var branchEditor: TemporaryBranchOverride?

  private struct ReferencesTarget: Identifiable {
    let id = UUID()
    var opening: UUID?
  }

  nonisolated static let inspectorWidth: CGFloat = 300
  let draft: ContentDraft
  let showInspector: Bool
  let onDelete: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      editor
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      if showInspector {
        Divider()
        inspector(for: draft)
          .frame(width: Self.inspectorWidth)
      }
    }
    .sheet(isPresented: $checkWriting) { WritingCheckSheet(draft: draft) }
    .sheet(isPresented: $showHistory) { DraftHistorySheet(draft: draft) }
    .sheet(item: $editorController.mediaRequest, onDismiss: { editorController.restoreEditorFocus() }) { request in
      if let target = request.target {
        DraftRefinementSheet(draft: draft, request: request, controller: editorController, target: target)
      } else {
        DraftMediaSheet(draft: draft, request: request, controller: editorController)
      }
    }
    .sheet(item: $editorController.researchActivity) { job in
      DraftResearchActivity(job: job)
    }
    .sheet(item: $references) { DraftReferencesSheet(draft: draft, opening: $0.opening) }
  }

  private var editor: some View {
    @Bindable var draft = self.draft
    let jobs = studio.draftMediaJobs.filter { $0.draftID == draft.id }
    let research = studio.draftResearchJobs.filter { $0.draftID == draft.id }

    return VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          ViewThatFits(in: .horizontal) {
            Label("Original text", systemImage: "doc.text")
            Image(systemName: "doc.text").accessibilityLabel("Original text")
          }
          .font(.subheadline.weight(.medium))
          .foregroundStyle(.secondary)
          .help("Your original text stays separate from generated versions.")
          Spacer()
          ViewThatFits(in: .horizontal) {
            editorTools
            editorTools.labelStyle(.titleOnly)
            editorTools.labelStyle(.iconOnly)
          }
          .layoutPriority(1)
          Menu {
            Text("Updated \(draft.updatedAt.formatted(date: .long, time: .shortened))")
            if !studio.draftFolders.isEmpty || draft.folderID != nil {
              Menu("Move to Folder", systemImage: "folder") {
                ForEach(studio.draftFolders) { folder in
                  Button {
                    studio.moveDraft(draft, to: folder)
                  } label: {
                    if draft.folderID == folder.id {
                      Label(folder.displayName, systemImage: "checkmark")
                    } else {
                      Text(folder.displayName)
                    }
                  }
                }
                if draft.folderID != nil {
                  if !studio.draftFolders.isEmpty { Divider() }
                  Button("Remove from Folder", systemImage: "folder.badge.minus") {
                    studio.moveDraft(draft, to: nil)
                  }
                }
              }
            }
            Button("Version History…", systemImage: "clock.arrow.circlepath") { showHistory = true }
            Button("Export Markdown…") { studio.exportDraft(draft) }
            Divider()
            Button("Delete Draft", role: .destructive, action: onDelete)
          } label: {
            Label("Draft Actions", systemImage: "ellipsis.circle")
          }
          .menuIndicator(.hidden)
          .labelStyle(.iconOnly)
          .help("Draft actions")
        }

        TextField("Draft title", text: $draft.title)
          .textFieldStyle(.plain)
          .font(.largeTitle.weight(.bold))
          .onChange(of: draft.title) { studio.draftEdited(draft) }

        Divider()
      }
      .padding(.horizontal, RichDraftEditorView.textInset)
      .padding(.top, 32)
      .padding(.bottom, 16)

      RichDraftEditorView(draft: draft, actions: editorActions, controller: editorController, mediaJobs: jobs,
                          researchJobs: research) {
        studio.draftEdited(draft)
      }
      .id(draft.id)
      .popover(item: $editorController.researchRequest,
               attachmentAnchor: .rect(.rect(editorController.researchRequest?.anchor ?? .zero))) { request in
        DraftResearchPrompt(editingSelection: request.range.length > 0) { question, model in
          editorController.researchRequest = nil
          studio.submitResearch(for: draft, request: request, controller: editorController, question: question, model: model)
        }
        .onDisappear { editorController.restoreEditorFocus() }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay(alignment: .bottomTrailing) {
        HStack(spacing: 10) {
          if studio.activeRun?.draftID == draft.id {
            Button("Review Results") { studio.selectedDestination = .composer }
              .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
          }
          // Keep research accessible from the keyboard and when its block scrolls out of view.
          if let latest = research.last {
            if research.count == 1 {
              Button("Research activity", systemImage: "globe") { editorController.researchActivity = latest }
                .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .help("Open live research activity")
            } else {
              Menu("Research activity", systemImage: "globe") {
                ForEach(research) { job in
                  Button(job.rounds.first?.instruction ?? "Research") { editorController.researchActivity = job }
                }
              }
              .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
            }
          }
          DraftStatisticsButton(draft: draft)
        }
        .padding(16)
      }

      if !jobs.isEmpty {
        DraftMediaProgress(jobs: jobs)
          .padding(.horizontal, RichDraftEditorView.textInset)
          .padding(.vertical, 12)
      }
    }
    .background(Color(nsColor: .textBackgroundColor))
  }

  private var editorTools: some View {
    HStack {
      let count = draft.references.count
      Button("Media", systemImage: "photo.on.rectangle") { editorController.openMedia(.library) }
        .help("Insert an image or video at the cursor")
      Button(count == 0 ? "References" : "References (\(count))", systemImage: "quote.opening") { references = .init() }
        .help("Sources for this draft")
      Button("Check Writing", systemImage: "text.badge.checkmark") { checkWriting = true }
        .disabled(draft.plainText.trimmed.isEmpty || !studio.storageHealth.isPersistent)
        .help("Check writing")
    }
  }

  private var editorActions: DraftEditorActions {
    DraftEditorActions(ask: { selection, action, instructions in
      studio.queueAgentEdit(DraftEditRequest(draftID: draft.id, draftTitle: draft.displayTitle, passage: selection.markdown,
                                             preceding: selection.preceding, action: action, instructions: instructions))
      openWindow(id: AppNavigation.agentWindowID)
    }, saveReference: { studio.saveReference($0, in: draft) }, openReference: { references = .init(opening: $0) },
    onPasteImages: { images in
      do {
        for data in images {
          try studio.keepImage(DraftLibraryImage(data: data, title: "Pasted image"), for: draft)
        }
        studio.showOverlay("Saved to Media Library", symbol: "photo.on.rectangle")
      } catch {
        studio.showOverlay("Pasted into draft. Couldn’t save to Media Library. \(error.localizedDescription)",
                           symbol: "exclamationmark.triangle", isError: true)
      }
    }, video: { id in studio.mediaAssets.first { $0.id == id && $0.kind.isVideoCompatible } }, player: { source, close in
      let view = NSHostingView(rootView: DraftVideoPlayer(source: source, close: close))
      view.sizingOptions = []
      return view
    }, pasteVideo: { url in
      do {
        let asset = try studio.keepVideo(DraftLibraryVideo(url: url, title: url.lastPathComponent), for: draft)
        studio.showOverlay("Video saved to Media Library", symbol: "film")
        return asset
      } catch {
        studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
        return nil
      }
    })
  }

  private func inspector(for draft: ContentDraft) -> some View {
    let workflow = studio.selectedWorkflow
    let version = workflow?.currentVersion
    let steps = WorkflowExecutionEngine.effectiveSteps(
      from: version?.steps ?? [],
      enabledPlatforms: draft.enabledPlatforms,
      temporaryBranches: draft.temporaryBranches
    )
    let shared = steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    let available = (PublishingPlatform.socialPlatforms + [.custom]).filter { platform in
      !steps.contains { $0.branchPlatform == platform }
    }

    return VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          if let run = studio.activeRun, run.draftID == draft.id {
            latestRun(run)
            Divider()
          }
          flowPicker(for: draft)

          if !shared.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(shared) { step in
                HStack(spacing: 10) {
                  Image(systemName: step.kind.symbolName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26, height: 26)
                    .background(Color.accentColor.opacity(0.1), in: Circle())
                  Text(step.displayLabel)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .help(step.kind.subtitle)
                if step.id != shared.last?.id {
                  Rectangle()
                    .fill(.separator)
                    .frame(width: 1, height: 9)
                    .frame(width: 26)
                }
              }
            }
          }

          Divider()

          VStack(alignment: .leading, spacing: 16) {
            HStack {
              Text("Platforms").font(.headline)
              Spacer()
              Button {
                if let platform = available.first { branchEditor = TemporaryBranchOverride(platform: platform) }
              } label: {
                Label("Add Branch", systemImage: "plus")
              }
              .buttonStyle(.borderless)
              .disabled(available.isEmpty)
              .help("Add a platform branch to this draft only")
            }

            ForEach(orderedCandidatePlatforms(for: draft, workflow: workflow)) { platform in
              HStack {
                platformToggle(platform, draft: draft, steps: steps)
                if let temporary = draft.temporaryBranches.first(where: { $0.platform == platform }) {
                  Button("Edit branch", systemImage: "pencil") { branchEditor = temporary }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Edit this draft’s \(platform.displayName) branch")
                }
              }
            }
          }
        }
        .padding(20)
      }

      Text("You’ll review each post before publishing.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.horizontal)
        .padding(.vertical, 10)

      Divider()

      let needsPlatformSelection = !(version?.targetPlatforms.isEmpty ?? true)
      Button {
        if let run = studio.activeRun, run.draftID == draft.id, run.workflowID == studio.selectedWorkflow?.id {
          studio.rerunRequest = WorkflowRerunRequest(run: run)
        } else {
          Task { await studio.runFlowForActiveDraft() }
        }
      } label: {
        let rerun = studio.activeRun?.draftID == draft.id && studio.activeRun?.workflowID == studio.selectedWorkflow?.id
        Label(rerun ? "Rerun Flow" : "Run Flow", systemImage: rerun ? "arrow.clockwise" : "play.fill")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .keyboardShortcut(.return, modifiers: .command)
      .disabled(
        studio.isExecutingFlow || version?.steps.isEmpty != false
          || draft.plainText.trimmed.isEmpty
          || (needsPlatformSelection && draft.enabledPlatforms.isEmpty)
          || !studio.storageHealth.isPersistent
      )
      .padding(.horizontal, 20)
      .frame(minHeight: 66)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .sheet(item: $branchEditor) { item in
      let editing = draft.temporaryBranches.contains { $0.id == item.id }
      TemporaryBranchSheet(branch: item, platforms: editing ? [item.platform] : available, editing: editing) { override in
        var branches = draft.temporaryBranches
        if let index = branches.firstIndex(where: { $0.id == override.id }) {
          branches[index] = override
        } else {
          branches.append(override)
        }
        draft.temporaryBranches = branches
        if !editing && !draft.enabledPlatforms.contains(override.platform) {
          draft.enabledPlatforms.append(override.platform)
        }
        studio.saveDraft(draft, successMessage: editing ? "Updated \(override.platform.displayName) branch" : "Added \(override.platform.displayName) to this draft")
      }
    }
  }

  private func latestRun(_ run: WorkflowRun) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Latest Run").font(.headline)
      Text("\(run.workflowName) v\(run.workflowVersionNumber)")
        .font(.callout)
      ProgressView(value: Double(run.completedStepCount), total: Double(max(1, run.totalActiveStepCount)))
      Text("\(run.status.displayName) · \(run.completedStepCount) of \(run.totalActiveStepCount) complete")
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
      HStack {
        if [.interrupted, .paused, .stopped, .failed].contains(run.status) {
          Button("Resume Flow") {
            Task { await studio.resumeRun(run) }
          }
          .disabled(studio.isExecutingFlow)
        }
        Button("Inspect Flow Run") {
          studio.openFlow(for: draft, workflowID: run.workflowID)
        }
      }
    }
  }

  private func flowPicker(for draft: ContentDraft) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Flow").font(.headline)
        Spacer()
        Button(studio.activeWorkflows.isEmpty ? "Browse Flows" : "Edit Flow") {
          studio.openFlow(for: draft, workflowID: studio.selectedWorkflow?.id)
        }
        .buttonStyle(.borderless)
      }

      if studio.activeWorkflows.isEmpty {
        Text("No saved flows").foregroundStyle(.secondary)
      } else {
        Picker("Saved Flow", selection: Binding(
          get: { studio.selectedWorkflow?.id },
          set: { id in
            guard let workflow = studio.activeWorkflows.first(where: { $0.id == id }) else { return }
            studio.selectedWorkflowID = workflow.id
            draft.selectedWorkflowID = workflow.id
            draft.selectedWorkflowVersionNumber = workflow.currentVersionNumber
            draft.enabledPlatforms = workflow.targetPlatforms
            studio.draftEdited(draft)
          }
        )) {
          ForEach(studio.activeWorkflows) { workflow in
            Text("\(workflow.name) v\(workflow.currentVersionNumber)").tag(Optional(workflow.id))
          }
        }
        .labelsHidden()
        .controlSize(.large)
      }
    }
  }

  private func platformToggle(
    _ platform: PublishingPlatform,
    draft: ContentDraft,
    steps: [WorkflowStepDefinition]
  ) -> some View {
    let plan = FlowExplainer.Plan(platform: platform, steps: steps)
    let isEnabled = Binding(
      get: { draft.enabledPlatforms.contains(platform) },
      set: { enabled in
        if enabled {
          draft.enabledPlatforms.append(platform)
        } else {
          draft.enabledPlatforms.removeAll { $0 == platform }
        }
        studio.draftEdited(draft)
      }
    )

    return Toggle(isOn: isEnabled) {
      HStack(alignment: .top, spacing: 9) {
        Image(systemName: plan.symbolName)
          .foregroundStyle(.secondary)
          .frame(width: 20, height: 16)
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(platform == .custom ? "Custom platforms" : platform.displayName).font(.body.weight(.medium))
            if draft.temporaryBranches.contains(where: { $0.platform == platform }) {
              Text("Draft only").font(.caption).foregroundStyle(.secondary)
            }
          }
          if !plan.steps.isEmpty {
            FlowExplanationText(plan: plan)
          }
        }
        Spacer(minLength: 0)
      }
    }
    .toggleStyle(.switch)
    .controlSize(.small)
    .accessibilityLabel(platform.displayName)
  }

  private func orderedCandidatePlatforms(for draft: ContentDraft, workflow: Workflow?) -> [PublishingPlatform] {
    var list: [PublishingPlatform] = workflow?.targetPlatforms ?? [.x, .linkedin, .youtube]
    for p in draft.enabledPlatforms where !list.contains(p) { list.append(p) }
    for b in draft.temporaryBranches where !list.contains(b.platform) { list.append(b.platform) }
    return list
  }
}

/// Dedicated full-height macOS sheet for adding a temporary branch customization without mutating the saved flow.
private struct TemporaryBranchSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State var branch: TemporaryBranchOverride
  let platforms: [PublishingPlatform]
  let editing: Bool
  let onSave: (TemporaryBranchOverride) -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(editing ? "Edit Temporary Branch" : "Add Temporary Branch")
          .font(.headline)
        Spacer()
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(18)

      Divider()

      Form {
        DestinationPlatformPicker(platform: branch.platform, custom: branch.customPlatform, platforms: platforms) { platform, custom in
          branch.platform = platform
          branch.customPlatform = custom
          branch.presetID = custom?.presetID
        }
        if let custom = branch.customPlatform {
          Picker("Variant", selection: $branch.presetID) {
            ForEach(custom.choices) { choice in Text(choice.name).tag(Optional(choice.presetID)) }
          }
        }
        RewriteWordLimitField(limit: $branch.wordLimit)
        Toggle("Translate this branch", isOn: Binding(get: { branch.languageCode != nil },
                                                       set: { branch.languageCode = $0 ? "ja" : nil }))
        if let languageCode = Binding($branch.languageCode) {
          Picker("Target Language", selection: languageCode) {
            ForEach(Language.all) { lang in
              Text(lang.name).tag(lang.code)
            }
          }
        }
        Toggle("Generate accompanying media", isOn: $branch.includeMedia)
        TextField("Branch instructions (optional)", text: $branch.customInstructions, axis: .vertical)
          .lineLimit(3...5)
        Text("This branch applies only to the current draft. Your saved flow will remain unchanged.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .formStyle(.grouped)

      Divider()

      HStack {
        Spacer()
        Button(editing ? "Save" : "Add Branch") {
          branch.customInstructions = branch.customInstructions.trimmed
          onSave(branch)
          dismiss()
        }
        .disabled((branch.wordLimit ?? 1) < 1 || (branch.platform == .custom && branch.customPlatform == nil))
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(minWidth: 460, minHeight: 440)
  }
}
