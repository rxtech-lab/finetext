import SwiftUI

struct NewTextView: View {
  @Environment(StudioController.self) private var studio
  @State private var checkWriting = false
  @State private var showAddTemporaryBranch = false

  @State private var showFlow = false
  let draft: ContentDraft
  let onDelete: () -> Void

  var body: some View {
    GeometryReader { geometry in
      let compact = geometry.size.width < 740
      HSplitView {
        editor(compact: compact)
          .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
        if !compact {
          inspector(for: draft)
            .frame(minWidth: 280, idealWidth: 310, maxWidth: 380, maxHeight: .infinity)
        }
      }
    }
    .sheet(isPresented: $checkWriting) { WritingCheckSheet(draft: draft) }
    .sheet(isPresented: $showFlow) {
      VStack(spacing: 0) {
        HStack {
          Text(draft.displayTitle).font(.headline).lineLimit(1)
          Spacer()
          Button("Done") { showFlow = false }
            .keyboardShortcut(.cancelAction)
        }
        .padding()
        Divider()
        inspector(for: draft)
      }
      .frame(width: 380, height: 580)
    }
  }

  private func editor(compact: Bool) -> some View {
    @Bindable var draft = self.draft

    return VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Label("Original text", systemImage: "doc.text")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
            .help("Your original text stays separate from generated versions.")
          Spacer()
          Button("Check Writing", systemImage: "text.badge.checkmark") { checkWriting = true }
            .disabled(draft.plainText.trimmed.isEmpty || !studio.storageHealth.isPersistent)
          if compact {
            Button("Flow", systemImage: "arrow.triangle.branch") { showFlow = true }
          }
          Menu {
            Text("Updated \(draft.updatedAt.formatted(date: .long, time: .shortened))")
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
          .onChange(of: draft.title) { studio.markDraftEdited(draft) }

        Divider()

        RichDraftEditorView(markdown: $draft.originalText) {
          studio.markDraftEdited(draft)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .padding(.horizontal, 24)
      .padding(.top, 32)
      .padding(.bottom, 16)
      .frame(maxWidth: 800)

      Divider()

      HStack(spacing: 10) {
        Text(LocalizableKey.characterCount.format(draft.plainText.count))
          .font(.callout.monospacedDigit())
          .foregroundStyle(.secondary)
        Spacer()
        if studio.activeRun?.draftID == draft.id {
          Button("Review Results") { studio.selectedDestination = .composer }
        }
        Button("Save Draft") { studio.saveDraft(draft) }
          .keyboardShortcut("s", modifiers: .command)
      }
      .buttonStyle(.bordered)
      .padding(.horizontal, 22)
      .frame(minHeight: 66)
    }
    .background(Color(nsColor: .textBackgroundColor))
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
                showAddTemporaryBranch = true
              } label: {
                Label("Add Branch", systemImage: "plus")
              }
              .buttonStyle(.borderless)
              .help("Add a platform branch to this draft only")
            }

            ForEach(orderedCandidatePlatforms(for: draft, workflow: workflow)) { platform in
              let branch = steps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
              platformToggle(platform, draft: draft, steps: branch)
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
        Task { await studio.runFlowForActiveDraft() }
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
    .sheet(isPresented: $showAddTemporaryBranch) {
      AddTemporaryBranchSheet { override in
        var branches = draft.temporaryBranches
        branches.removeAll { $0.platform == override.platform }
        branches.append(override)
        draft.temporaryBranches = branches
        if !draft.enabledPlatforms.contains(override.platform) {
          draft.enabledPlatforms.append(override.platform)
        }
        studio.saveDraft(draft, successMessage: "Added \(override.platform.displayName) to this draft")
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
            showFlow = false
            Task { await studio.resumeRun(run) }
          }
          .disabled(studio.isExecutingFlow)
        }
        Button("Inspect Flow Run") {
          studio.selectedWorkflowID = run.workflowID
          studio.selectedDestination = .flows
        }
      }
    }
  }

  private func flowPicker(for draft: ContentDraft) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Flow").font(.headline)
        Spacer()
        Button(studio.activeWorkflows.isEmpty ? "Browse Flows" : "Edit Flow") { studio.selectedDestination = .flows }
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
            studio.saveDraft(draft)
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
    let isEnabled = Binding(
      get: { draft.enabledPlatforms.contains(platform) },
      set: { enabled in
        if enabled {
          draft.enabledPlatforms.append(platform)
        } else {
          draft.enabledPlatforms.removeAll { $0 == platform }
        }
        studio.saveDraft(draft)
      }
    )

    return Toggle(isOn: isEnabled) {
      HStack(alignment: .top, spacing: 9) {
        Image(systemName: platform.symbolName)
          .foregroundStyle(.secondary)
          .frame(width: 20, height: 16)
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(platform.displayName).font(.body.weight(.medium))
            if draft.temporaryBranches.contains(where: { $0.platform == platform }) {
              Text("Draft only").font(.caption).foregroundStyle(.secondary)
            }
          }
          if !steps.isEmpty {
            Text(steps.map(\.displayLabel).joined(separator: " → "))
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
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
struct AddTemporaryBranchSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var platform: PublishingPlatform = .threads
  @State private var translateBranch = false
  @State private var languageCode = "ja"
  @State private var instructions = ""
  @State private var includeMedia = false
  let onAdd: (TemporaryBranchOverride) -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Add Temporary Branch")
          .font(.headline)
        Spacer()
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(18)

      Divider()

      Form {
        Picker("Platform", selection: $platform) {
          ForEach(PublishingPlatform.socialPlatforms) { p in
            Label(p.displayName, systemImage: p.symbolName).tag(p)
          }
        }
        Toggle("Translate this branch", isOn: $translateBranch)
        if translateBranch {
          Picker("Target Language", selection: $languageCode) {
            ForEach(Language.all) { lang in
              Text(lang.name).tag(lang.code)
            }
          }
        }
        Toggle("Generate accompanying media", isOn: $includeMedia)
        TextField("Branch instructions (optional)", text: $instructions, axis: .vertical)
          .lineLimit(3...5)
        Text("This branch applies only to the current draft. Your saved flow will remain unchanged.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      .formStyle(.grouped)

      Divider()

      HStack {
        Spacer()
        Button("Add Branch") {
          onAdd(
            TemporaryBranchOverride(
              platform: platform,
              languageCode: translateBranch ? languageCode : nil,
              customInstructions: instructions.trimmed,
              includeMedia: includeMedia
            )
          )
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(minWidth: 460, minHeight: 380)
  }
}
