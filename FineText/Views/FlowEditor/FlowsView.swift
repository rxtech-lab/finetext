import SwiftUI

/// Saved Flows library + Visual Flow Editor with shared/branched steps, move-across-split confirmation,
/// Fact Check review panel, and Film Studio cloud/local step recovery.
struct FlowsView: View {
  @Environment(StudioController.self) private var studio
  @Environment(ProviderStore.self) private var providers
  @State private var mode: FlowViewMode = .editor
  @State private var draftSteps: [WorkflowStepDefinition] = []
  @State private var hasUnsavedChanges = false

  // Dedicated CUD sheets
  @State private var showCreateFlowSheet = false
  @State private var insertion: StepInsertion?
  @State private var pendingRemoval: WorkflowStepDefinition?
  @State private var showInspector = true
  @State private var hoveredStepID: UUID?

  private struct StepInsertion: Identifiable {
    let id = UUID()
    let branch: PublishingPlatform?
    var after: UUID?
  }
  @State private var showVersionsSheet = false
  @State private var pendingSplitMove: SplitMovePreview?
  @State private var pendingConsolidation: ConsolidationCheck?
  @State private var reviewing: StepResult?
  @State private var showFactCheckSheet = false
  @State private var pendingDeleteWorkflow: Workflow?
  @State private var validationWarning: String?

  enum FlowViewMode: String, CaseIterable, Identifiable {
    case editor = "Flow Editor"
    case library = "Saved Flows"
    var id: String { rawValue }
  }

  var body: some View {
    VStack(spacing: 0) {
      topHeader
      Divider()

      if studio.selectedWorkflow == nil {
        ContentUnavailableView("No Saved Flows", systemImage: "arrow.triangle.branch",
          description: Text("Create a flow to start adding steps."))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if mode == .library {
        savedFlowsLibrary
      } else {
        flowEditorWorkspace
      }
    }
    .onAppear { loadStepsFromSelectedWorkflow() }
    .onChange(of: studio.selectedWorkflow?.id) { loadStepsFromSelectedWorkflow() }
    .sheet(isPresented: $showCreateFlowSheet) {
      CreateFlowSheet { name, summary, platforms, translateFirst, lang in
        _ = studio.createWorkflow(name: name, summary: summary, platforms: platforms, translateBeforeSplit: translateFirst, languageCode: lang)
        loadStepsFromSelectedWorkflow()
        mode = .editor
      }
    }
    .sheet(item: $insertion) { target in
      AddStepSheet(targetBranch: target.branch, allowsSplit: !hasSplit && target.after == nil) { kind in
        insertStep(kind: kind, at: target)
      }
    }
    .confirmationDialog(
      "Remove “\(pendingRemoval?.displayLabel ?? "")” from this flow?",
      isPresented: Binding(
        get: { pendingRemoval != nil },
        set: { if !$0 { pendingRemoval = nil } }
      ),
      titleVisibility: .visible,
      presenting: pendingRemoval
    ) { step in
      Button(hasUnsavedChanges ? "Remove Step and Save Changes" : "Remove Step", role: .destructive) { removeStep(step) }
      Button("Cancel", role: .cancel) {}
    }
    .sheet(isPresented: $showVersionsSheet) {
      if let wf = studio.selectedWorkflow {
        FlowVersionsSheet(workflow: wf) { version in
          studio.restoreVersion(version, in: wf)
          loadStepsFromSelectedWorkflow()
        }
      }
    }
    .sheet(item: $pendingSplitMove) { preview in
      MoveAcrossSplitSheet(preview: preview) { selectedPlatforms in
        let result = WorkflowGraphValidator.applyMoveBelowSplit(
          stepID: preview.step.id,
          in: draftSteps,
          selectedPlatforms: selectedPlatforms
        )
        draftSteps = result.updatedSteps
        if studio.selectedStepID == preview.step.id {
          studio.selectedStepID = draftSteps.first { $0.kind == .splitByPlatform }?.id
        }
        hasUnsavedChanges = true
        if let run = studio.activeRun {
          for stepID in result.affectedStepIDs {
            if let existing = run.result(for: stepID), existing.state == .completed {
              existing.state = .outdated
            }
          }
          try? studio.context.save()
        }
        studio.showOverlay("Moved \(preview.step.title) into \(selectedPlatforms.count) branch(es)", symbol: "arrow.triangle.branch")
      }
    }
    .sheet(item: $reviewing) { result in
      if let run = studio.activeRun, run.id == result.runID, let markup = result.correctionMarkup {
        let refs = studio.researchReferences.filter { $0.runID == run.id && $0.stepID == result.stepID }
        WritingReviewSheet(kind: result.stepKind, initial: markup, references: refs.map(\.payload), isWorkflow: true) { edited in
          studio.workflowEngine.approveReviewStep(in: run, stepID: result.stepID, markup: edited)
          Task { await studio.resumeRun(run) }
        }
      }
    }
    .sheet(isPresented: $showFactCheckSheet) {
      FactCheckReviewSheet(
        references: studio.activeRun.map { run in studio.researchReferences.filter { $0.runID == run.id } } ?? []
      )
    }
    .alert(
      "Consolidate Above Split",
      isPresented: Binding(
        get: { pendingConsolidation != nil },
        set: { if !$0 { pendingConsolidation = nil } }
      )
    ) {
      if pendingConsolidation?.canConsolidate == true {
        Button("Consolidate as Shared Step") {
          if let consolidated = WorkflowGraphValidator.applyConsolidationAboveSplit(kind: .translate, in: draftSteps) {
            draftSteps = consolidated
            if let selected = studio.selectedStepID, !consolidated.contains(where: { $0.id == selected }) {
              studio.selectedStepID = consolidated.first { $0.isShared && $0.kind == .translate }?.id
            }
            hasUnsavedChanges = true
            studio.showOverlay("Moved Translate back above Split", symbol: "arrow.up.circle")
          }
          pendingConsolidation = nil
        }
      }
      Button("Close", role: .cancel) { pendingConsolidation = nil }
    } message: {
      if let check = pendingConsolidation {
        Text(check.canConsolidate
          ? "All branches have compatible inputs and identical translation settings. Consolidate into 1 shared translation?"
          : "Resolve these differences first:\n• " + check.differences.joined(separator: "\n• "))
      }
    }
    .confirmationDialog(
      "Delete “\(pendingDeleteWorkflow?.name ?? "")”?",
      isPresented: Binding(
        get: { pendingDeleteWorkflow != nil },
        set: { if !$0 { pendingDeleteWorkflow = nil } }
      ),
      titleVisibility: .visible,
      presenting: pendingDeleteWorkflow
    ) { workflow in
      Button("Delete Flow", role: .destructive) { studio.deleteWorkflow(workflow) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("This removes the flow from future selection while preserving existing drafts and published posts.")
    }
  }

  private var topHeader: some View {
    let wf = studio.selectedWorkflow
    let run = studio.activeRun
    return HStack(spacing: 12) {
      Picker("View", selection: $mode) {
        ForEach(FlowViewMode.allCases) { m in
          Text(m.rawValue).tag(m)
        }
      }
      .labelsHidden()
      .pickerStyle(.segmented)
      .frame(width: 210)

      if let wf {
        if mode == .editor {
          Text("\(wf.name) v\(wf.currentVersionNumber)")
            .font(.headline)
        }
        if let run, run.workflowID == wf.id {
          Text("\(run.completedStepCount) of \(run.totalActiveStepCount) complete")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.quaternary, in: Capsule())
        }
      }

      Spacer()

      if mode == .library || wf == nil {
        Button {
          showCreateFlowSheet = true
        } label: {
          Label("Create Flow", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
      } else {
        if let run, run.status == .running {
          Button("Pause") { studio.pauseActiveRun() }
            .buttonStyle(.bordered)
        }
        Button("Versions") { showVersionsSheet = true }
          .buttonStyle(.bordered)
          .disabled(wf == nil)

        Button("Save Flow") { _ = saveChanges() }
          .buttonStyle(.borderedProminent)
          .disabled(!hasUnsavedChanges || wf == nil)

        Button {
          showInspector.toggle()
        } label: {
          Image(systemName: "sidebar.right")
        }
        .help(showInspector ? "Hide Step Inspector" : "Show Step Inspector")
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 10)
    .background(.bar)
  }

  // MARK: - Saved Flows Library

  private var savedFlowsLibrary: some View {
    HSplitView {
      List(selection: Binding(
        get: { studio.selectedWorkflowID },
        set: { studio.selectedWorkflowID = $0 }
      )) {
        Section("Saved Flows") {
          ForEach(studio.activeWorkflows) { wf in
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                Text(wf.name)
                  .font(.headline)
                Spacer()
                Text("v\(wf.currentVersionNumber)")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              Text(wf.targetPlatforms.map(\.displayName).joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .tag(Optional(wf.id))
            .contextMenu {
              Button("Delete Flow…", systemImage: "trash", role: .destructive) {
                pendingDeleteWorkflow = wf
              }
            }
          }
        }
      }
      .listStyle(.inset)
      .frame(minWidth: 216, idealWidth: 248, maxWidth: 300)

      if let wf = studio.selectedWorkflow, let version = wf.currentVersion {
        let steps = version.steps
        let platforms = branchPlatforms(in: steps)
        VStack(spacing: 0) {
          savedFlowHeader(wf)
          Divider()
          WorkflowGraphView(steps: steps, platforms: platforms, addStep: nil) { step in
            stepLabel(step, platformCount: platforms.count)
              .padding(.horizontal, 8)
              .background {
                if step.kind == .splitByPlatform {
                  RoundedRectangle(cornerRadius: 12)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .strokeBorder(.secondary.opacity(0.38))
                }
              }
              .help(step.displayLabel)
          }
          .id(version.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView("Select a Flow", systemImage: "arrow.triangle.branch")
      }
    }
  }

  private func savedFlowHeader(_ wf: Workflow) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 4) {
          Text(wf.name)
            .font(.title2.weight(.semibold))
            .lineLimit(1)
            .help(wf.name)
          Text("Version \(wf.currentVersionNumber) · Used in \(wf.usageCount) drafts")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Button("Use Flow") {
          if let draft = studio.activeDraft {
            draft.selectedWorkflowID = wf.id
            draft.selectedWorkflowVersionNumber = wf.currentVersionNumber
            draft.enabledPlatforms = wf.targetPlatforms
            studio.saveDraft(draft)
          }
          studio.selectedDestination = .newText
        }
        .buttonStyle(.borderedProminent)

        Button("Edit") {
          loadStepsFromSelectedWorkflow()
          mode = .editor
        }
        .buttonStyle(.bordered)

        Menu {
          Button("Duplicate", systemImage: "plus.square.on.square") {
            studio.duplicateWorkflow(wf)
          }
          Button("Versions", systemImage: "clock.arrow.circlepath") {
            showVersionsSheet = true
          }
          Divider()
          Button("Delete Flow…", systemImage: "trash", role: .destructive) {
            pendingDeleteWorkflow = wf
          }
        } label: {
          Label("More flow actions", systemImage: "ellipsis")
            .labelStyle(.iconOnly)
            .frame(width: 18, height: 16)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More flow actions")
      }
      if !wf.summary.isEmpty {
        Text(wf.summary)
          .foregroundStyle(.secondary)
          .lineLimit(3)
          .help(wf.summary)
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 16)
  }

  // MARK: - Visual Flow Editor

  private var flowEditorWorkspace: some View {
    HSplitView {
      VStack(spacing: 0) {
        if let validationWarning {
          HStack {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
            Text(validationWarning).font(.callout)
            Spacer()
          }
          .padding(10)
          .background(Color.red.opacity(0.1))
        }

        WorkflowGraphView(steps: draftSteps, platforms: resolvedBranchPlatforms, addStep: { branch in
          insertion = StepInsertion(branch: branch)
        }) { step in
          stepNode(step)
        }

        Divider()

        // Bottom status & CTA bar (matching Section 2 Step 4 mockup)
        HStack {
          let readyCount = studio.compositions(for: studio.activeRun?.id).count
          let flaggedCount = studio.activeRun.map { run in studio.researchReferences.filter { $0.runID == run.id && $0.requiresAttention }.count } ?? 0

          Text("\(readyCount) destination\(readyCount == 1 ? "" : "s") ready")
            .font(.callout)
            .foregroundStyle(.secondary)

          if flaggedCount > 0 {
            Button {
              showFactCheckSheet = true
            } label: {
              Label("\(flaggedCount) claim warning\(flaggedCount == 1 ? "" : "s")", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }

          Spacer()

          Button {
            guard !hasUnsavedChanges || saveChanges() else { return }
            Task { await studio.runFlowForActiveDraft() }
          } label: {
            Label(hasUnsavedChanges ? "Save & Run" : "Run Flow", systemImage: "play.fill")
          }
          .buttonStyle(.bordered)
          .disabled(studio.activeDraft == nil || draftSteps.isEmpty)

          if let run = studio.activeRun, run.workflowID == studio.selectedWorkflow?.id,
             let pending = run.stepResults.first(where: { $0.state == .needsReview && $0.correctionMarkup != nil }) {
            Button("Review Suggestions…") { reviewing = pending }
              .buttonStyle(.borderedProminent)
              .disabled(run.status == .running)
          } else {
            Button("Review Ready Posts") { studio.selectedDestination = .composer }
              .buttonStyle(.borderedProminent)
          }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
      }
      .frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)

      if showInspector {
        stepInspectorPane
          .frame(minWidth: 280, idealWidth: 310, maxWidth: 380, maxHeight: .infinity)
      }
    }
  }

  private var hasSplit: Bool {
    draftSteps.contains { $0.kind == .splitByPlatform }
  }

  private func inspect(_ step: WorkflowStepDefinition) {
    studio.selectedStepID = step.id
    showInspector = true
  }

  private func stepLabel(_ step: WorkflowStepDefinition, platformCount: Int, result: StepResult? = nil) -> some View {
    let split = step.kind == .splitByPlatform
    return HStack(spacing: 8) {
      Image(systemName: result?.state.symbolName ?? step.kind.symbolName)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(result.map { color(for: $0.state) } ?? (split ? Color.accentColor : .secondary))
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        if split {
          ViewThatFits(in: .horizontal) {
            Text(step.displayLabel).fixedSize()
            Text("Split")
          }
          .font(.callout.weight(.semibold))
        } else {
          Text(step.displayLabel)
            .font(.callout.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
        }
        if let result, result.state != .completed && result.state != .waiting {
          Text(result.state == .running ? result.progressLabel ?? result.state.displayName : result.state.displayName)
            .foregroundStyle(color(for: result.state))
            .font(.caption)
            .lineLimit(2)
        } else if split {
          Text("\(platformCount) platform\(platformCount == 1 ? "" : "s")")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if let model = step.modelRef, step.kind.modelKind != nil {
          Text(providers.displayName(model))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, split ? 12 : 6)
    .frame(minHeight: 32)
    .contentShape(Rectangle())
  }

  private func stepNode(_ step: WorkflowStepDefinition) -> some View {
    let selected = studio.selectedStepID == step.id
    let hovered = hoveredStepID == step.id
    let split = step.kind == .splitByPlatform
    let result = studio.activeRun?.result(for: step.id)
    let shape = RoundedRectangle(cornerRadius: split ? 12 : 7)
    return HStack(spacing: 4) {
      Button {
        inspect(step)
      } label: {
        stepLabel(step, platformCount: resolvedBranchPlatforms.count, result: result)
      }
      .buttonStyle(.plain)
      .accessibilityValue(result?.state.displayName ?? "")

      Menu {
        stepActions(step)
      } label: {
        Image(systemName: "ellipsis")
          .frame(width: 18, height: 20)
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(.hidden)
      .fixedSize()
      .opacity(hovered || selected || split ? 1 : 0.45)
      .help("Actions for \(step.displayLabel)")
      .accessibilityLabel("Actions for \(step.displayLabel)")
    }
    .padding(.horizontal, 8)
    .background {
      if split { shape.fill(Color(nsColor: .controlBackgroundColor)) }
      shape.fill(selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(hovered ? 0.1 : 0))
    }
    .overlay(shape.strokeBorder(selected ? Color.accentColor : .secondary.opacity(split ? 0.38 : 0), lineWidth: selected ? 1.5 : 1))
    .contentShape(shape)
    .onHover { inside in
      if inside { hoveredStepID = step.id }
      else if hoveredStepID == step.id { hoveredStepID = nil }
    }
    .contextMenu { stepActions(step) }
    .help(result.map { "\(step.displayLabel) · \($0.state.displayName)" } ?? step.displayLabel)
  }

  @ViewBuilder
  private func stepActions(_ step: WorkflowStepDefinition) -> some View {
    let group = orderedSteps(in: step.branchPlatform)
    let index = group.firstIndex { $0.id == step.id } ?? 0
    let split = step.kind == .splitByPlatform
    Button("Inspect Step", systemImage: "sidebar.right") { inspect(step) }
    if step.kind.outputType == .references {
      Button("Open Fact Check Claims…", systemImage: "checkmark.shield") { showFactCheckSheet = true }
    }
    Divider()
    if split {
      Button("Add Shared Step…", systemImage: "plus") { insertion = StepInsertion(branch: nil) }
      Menu("Add Step to Branch", systemImage: "arrow.triangle.branch") {
        ForEach(resolvedBranchPlatforms) { platform in
          Button(platform.displayName, systemImage: platform.symbolName) { insertion = StepInsertion(branch: platform) }
        }
      }
    } else {
      Button("Add Step After…", systemImage: "plus") {
        insertion = StepInsertion(branch: step.branchPlatform, after: step.id)
      }
    }

    if step.kind != .originalText && !split {
      if index > 0 && group[index - 1].kind != .originalText && group[index - 1].kind != .splitByPlatform {
        Button("Move Up", systemImage: "arrow.up") { moveStep(step, delta: -1) }
      }
      if index + 1 < group.count && group[index + 1].kind != .splitByPlatform {
        Button("Move Down", systemImage: "arrow.down") { moveStep(step, delta: 1) }
      }
      if step.isShared && hasSplit {
        Button("Move Below Split…", systemImage: "arrow.triangle.branch") {
          pendingSplitMove = WorkflowGraphValidator.previewMoveBelowSplit(stepID: step.id, in: draftSteps)
        }
      }
    }
    if split || (step.kind == .translate && !step.isShared) {
      Button("Consolidate Translate Above Split…", systemImage: "arrow.triangle.merge") {
        pendingConsolidation = WorkflowGraphValidator.checkConsolidationAboveSplit(kind: .translate, in: draftSteps)
      }
    }
    if step.kind != .originalText {
      Divider()
      Button("Remove Step…", systemImage: "trash", role: .destructive) { pendingRemoval = step }
    }
  }

  private func publishingAccountPicker(for step: WorkflowStepDefinition, platform: PublishingPlatform) -> some View {
    let accounts = studio.accounts.filter { $0.platform == platform }
    // Every step on this branch contributes to the same published post.
    let preferredID = orderedSteps(in: platform).last(where: { $0.preferredAccountID != nil })?.preferredAccountID
    let missing = preferredID != nil && !accounts.contains { $0.id == preferredID }
    return Section {
      Picker("Account", selection: Binding(
        get: { preferredID },
        set: { id in
          guard id != preferredID else { return }
          for index in draftSteps.indices where draftSteps[index].branchPlatform == platform {
            draftSteps[index].preferredAccountID = draftSteps[index].id == step.id ? id : nil
          }
          hasUnsavedChanges = true
        }
      )) {
        Text("In Composer").tag(nil as UUID?)
        if missing { Text("Account unavailable").tag(preferredID).disabled(true) }
        ForEach(accounts) { account in
          Text(account.accountLabel).tag(Optional(account.id))
        }
      }
      .accessibilityLabel("\(platform.displayName) publishing account")
      .help("Choose an account for the entire \(platform.displayName) branch, or select one later in Composer.")
    } header: {
      Text("Publishing to \(platform.displayName)")
    } footer: {
      if accounts.isEmpty {
        Text("Connect a \(platform.displayName) account in Accounts.")
      } else if platform == .x {
        Text("Confirm metered API use in Composer before publishing to X.")
      }
    }
  }

  private var stepInspectorPane: some View {
    VStack(spacing: 0) {
      if let step = draftSteps.first(where: { $0.id == studio.selectedStepID }) {
        HStack(spacing: 12) {
          Image(systemName: step.kind.symbolName)
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(.tint)
            .frame(width: 40, height: 40)
            .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
          VStack(alignment: .leading, spacing: 3) {
            Text(step.displayLabel)
              .font(.title3.weight(.semibold))
              .accessibilityAddTraits(.isHeader)
            Text(step.kind.subtitle)
              .font(.callout)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        Divider()

        Form {
          StepConfiguration(step: Binding(
            get: { draftSteps.first { $0.id == step.id } ?? step },
            set: { updated in
              guard let index = draftSteps.firstIndex(where: { $0.id == step.id }),
                    draftSteps[index] != updated else { return }
              draftSteps[index] = updated
              hasUnsavedChanges = true
            }
          ))

          if let platform = step.branchPlatform {
            publishingAccountPicker(for: step, platform: platform)
          }

          if let run = studio.activeRun, let result = run.result(for: step.id) {
            Section("Execution") {
              executionDetails(step: step, result: result, run: run)
            }
          }

          if step.kind.outputType == .references {
            Button("Open Fact Check Claims") {
              showFactCheckSheet = true
            }
            .buttonStyle(.bordered)
          }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .id(step.id)
      } else {
        ContentUnavailableView("No Step Selected", systemImage: "sidebar.right",
          description: Text("Select a step in the flow to see its settings and results."))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(.background.secondary.opacity(0.45))
    .accessibilityLabel("Step Inspector")
  }

  private func executionDetails(step: WorkflowStepDefinition, result: StepResult, run: WorkflowRun) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label(result.state.displayName, systemImage: result.state.symbolName)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(color(for: result.state))
        Spacer()
        if let cost = result.costUSD {
          Text(CostSummary.usd(cost))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }

      if let error = result.errorMessage {
        Text(error)
          .font(.caption)
          .foregroundStyle(.orange)
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
      }

      if result.state == .interrupted {
        if result.generationLocation == .cloud && result.externalJobID != nil {
          Text("The existing cloud job may still be running. Check status before requesting another render.")
            .font(.caption)
            .foregroundStyle(.secondary)
          Button("Check Status") {
            Task {
              try? await studio.workflowEngine.checkAndResumeInterruptedStep(
                in: run,
                stepID: step.id,
                originalText: studio.activeDraft?.originalText ?? ""
              )
              studio.reloadAll()
            }
          }
          .buttonStyle(.borderedProminent)
          Button("Resume Existing Job") {
            Task {
              try? await studio.workflowEngine.checkAndResumeInterruptedStep(
                in: run,
                stepID: step.id,
                originalText: studio.activeDraft?.originalText ?? ""
              )
              studio.reloadAll()
            }
          }
          .buttonStyle(.bordered)
        } else {
          Text("Local rendering stopped before completion. Restarting locally will begin the render again.")
            .font(.caption)
            .foregroundStyle(.secondary)
          Button("Restart Locally") {
            Task {
              try? await studio.workflowEngine.restartInterruptedLocalStep(
                in: run,
                stepID: step.id,
                originalText: studio.activeDraft?.originalText ?? ""
              )
              studio.reloadAll()
            }
          }
          .buttonStyle(.borderedProminent)
        }
      } else if result.state == .needsReview, result.correctionMarkup != nil {
        Button("Review Suggestions…") { reviewing = result }
          .buttonStyle(.borderedProminent)
          .disabled(run.status == .running)
      } else if result.state == .needsReview {
        Button("Approve & Continue") {
          studio.workflowEngine.approveReviewStep(in: run, stepID: step.id)
          Task { await studio.resumeRun(run) }
        }
        .buttonStyle(.borderedProminent)
      }

      if !result.outputText.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text("OUTPUT")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
          Text(result.outputText)
            .font(.caption)
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        }
      }
    }
  }

  private var resolvedBranchPlatforms: [PublishingPlatform] {
    branchPlatforms(in: draftSteps)
  }

  private func branchPlatforms(in steps: [WorkflowStepDefinition]) -> [PublishingPlatform] {
    var list = steps.first(where: { $0.kind == .splitByPlatform })?.splitPlatforms ?? []
    for step in steps {
      if let p = step.branchPlatform, !list.contains(p) { list.append(p) }
    }
    return list
  }

  private func saveChanges() -> Bool {
    guard let workflow = studio.selectedWorkflow else { return false }
    do {
      let edges = WorkflowGraphBuilder.deriveEdges(from: draftSteps)
      _ = try WorkflowGraphValidator.topologicalOrder(steps: draftSteps, edges: edges)
      validationWarning = nil
      guard studio.saveNewVersion(of: workflow, steps: draftSteps, changeNote: "Edited workflow steps") != nil else { return false }
      hasUnsavedChanges = false
      return true
    } catch {
      validationWarning = error.localizedDescription
      return false
    }
  }

  private func loadStepsFromSelectedWorkflow() {
    validationWarning = nil
    draftSteps = studio.selectedWorkflow?.currentVersion?.steps ?? []
    hasUnsavedChanges = false
    if studio.selectedStepID == nil || !draftSteps.contains(where: { $0.id == studio.selectedStepID }) {
      studio.selectedStepID = draftSteps.first?.id
    }
  }

  private func orderedSteps(in branch: PublishingPlatform?) -> [WorkflowStepDefinition] {
    draftSteps.filter { $0.branchPlatform == branch }.sorted { $0.orderIndex < $1.orderIndex }
  }

  private func updateGroup(_ group: [WorkflowStepDefinition], in branch: PublishingPlatform?) {
    let offset = draftSteps.firstIndex { $0.branchPlatform == branch } ?? draftSteps.endIndex
    var updated = draftSteps.filter { $0.branchPlatform != branch }
    let ordered = group.enumerated().map { index, step in
      var step = step
      step.orderIndex = index
      return step
    }
    updated.insert(contentsOf: ordered, at: offset)
    draftSteps = updated
    hasUnsavedChanges = true
  }

  private func insertStep(kind: StepKind, at target: StepInsertion) {
    var group = orderedSteps(in: target.branch)
    var step = WorkflowStepDefinition(kind: kind, branchPlatform: target.branch)
    if kind == .translate {
      step.targetLanguageCode = "ja"
      step.title = "Translate → Japanese"
    }
    if kind == .splitByPlatform {
      step.splitPlatforms = resolvedBranchPlatforms.isEmpty ? [.x, .linkedin, .youtube] : resolvedBranchPlatforms
    }
    let after = group.firstIndex { $0.id == target.after }.map { $0 + 1 }
    let index = after ?? group.firstIndex { $0.kind == .splitByPlatform } ?? group.count
    group.insert(step, at: index)
    updateGroup(group, in: target.branch)
    inspect(step)
    studio.showOverlay("Added \(step.displayLabel)", symbol: "plus.circle")
  }

  private func moveStep(_ step: WorkflowStepDefinition, delta: Int) {
    var group = orderedSteps(in: step.branchPlatform)
    guard let index = group.firstIndex(where: { $0.id == step.id }),
          group.indices.contains(index + delta) else { return }
    group.swapAt(index, index + delta)
    updateGroup(group, in: step.branchPlatform)
    studio.showOverlay("Moved \(step.displayLabel)", symbol: delta < 0 ? "arrow.up" : "arrow.down")
  }

  private func removeStep(_ step: WorkflowStepDefinition) {
    let group = orderedSteps(in: step.branchPlatform).filter { $0.id != step.id }
    updateGroup(group, in: step.branchPlatform)
    if studio.selectedStepID == step.id {
      studio.selectedStepID = group.first?.id ?? orderedSteps(in: nil).first?.id
    }
    _ = saveChanges()
  }

  private func color(for state: StepExecutionState) -> Color {
    switch state {
    case .completed: .green
    case .running: .blue
    case .needsReview, .interrupted, .needsVerification, .outdated: .orange
    case .failed: .red
    case .waiting, .skipped: .secondary
    }
  }
}

private struct StepConfiguration: View {
  @Binding var step: WorkflowStepDefinition

  var body: some View {
    if let kind = step.kind.modelKind {
      Section {
        let textPurpose: Preferences.Purpose = step.kind == .translate ? .translate : .rewrite
        StepModelPicker(
          kind: kind, purpose: kind == .image ? .image : textPurpose,
          selected: step.modelRef, inline: true, isVideo: step.kind == .generateVideo
        ) { step.modelRef = $0 }

        if step.kind == .translate {
          Picker("Target language", selection: Binding(
            get: { step.targetLanguageCode ?? "ja" },
            set: {
              step.targetLanguageCode = $0
              step.title = "Translate → \(Language.named(code: $0).name)"
            }
          )) {
            ForEach(Language.all) { language in
              Text(language.name).tag(language.code)
            }
          }
        } else if step.kind == .rewrite {
          Picker("Tone", selection: Binding(
            get: { Tone(rawValue: step.toneRaw ?? "") ?? .natural },
            set: { step.toneRaw = $0.rawValue }
          )) {
            ForEach(Tone.allCases) { tone in
              Text(tone.title).tag(tone)
            }
          }
        }
        if step.kind.usesSearch { SearchSettingsButton() }
      } footer: {
        if step.kind == .generateVideo {
          Text(step.modelRef == nil
               ? "Choose a model to write a shot prompt from your draft. Automatic sends your instructions directly to Film Studio."
               : "The selected model writes the shot prompt from your draft and instructions. Film Studio renders the clip.")
        }
      }
    }

    if step.kind == .generateVideo || step.kind == .generateMusic {
      Section {
        Picker("Location", selection: $step.generationLocation) {
          ForEach(MediaGenerationLocation.allCases, id: \.self) { location in
            Text(location.displayName).tag(location)
          }
        }
        Stepper(value: Binding(
          get: { step.durationSeconds ?? 10 },
          set: { step.durationSeconds = $0 }
        ), in: step.kind == .generateVideo ? 3...15 : 5...60, step: step.kind == .generateVideo ? 1 : 5) {
          HStack {
            Text("Duration")
            Spacer()
            Text("\(step.durationSeconds ?? 10)s").monospacedDigit()
          }
        }
      }
    }

    if step.kind != .originalText && step.kind != .splitByPlatform {
      Section {
        TextEditor(text: $step.instructions)
          .font(.body)
          .scrollContentBackground(.hidden)
          .frame(height: 112)
          .overlay(alignment: .topLeading) {
            if step.instructions.isEmpty {
              Text("Add instructions for this step…")
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
          }
          .accessibilityLabel("Instructions")
        Toggle(step.kind.isWritingCheck ? "Pause even without suggestions" : "Pause for review",
               isOn: $step.requiresReview)
          .toggleStyle(.switch)
      } header: {
        Text("Instructions")
      } footer: {
        if step.kind == .sourcePageCheck || step.kind == .referenceCheck {
          Text("Add public HTTPS links in Instructions or the draft. Up to five pages are checked.")
        }
      }
    }
  }
}

struct StepModelPicker: View {
  @Environment(ProviderStore.self) private var providers
  @Environment(Preferences.self) private var preferences
  @Environment(\.openSettings) private var openSettings
  let kind: ModelKind
  let purpose: Preferences.Purpose
  let selected: ModelRef?
  var inline = false
  var isVideo = false
  let onPick: (ModelRef?) -> Void

  private var modelLabel: String { isVideo ? "Video Prompt Model" : LocalizableKey.model.string }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if inline {
        LabeledContent(modelLabel) { menu }
      } else {
        Text(modelLabel)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        menu
      }
      if let selected, !providers.isAvailable(selected) {
        Label("Model unavailable. Choose another model or Automatic.", systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var menu: some View {
    LazyPullDownMenu(title: selected.map(providers.displayName) ?? "Automatic") {
      let menu = ModelMenuEntries(providers: providers, preferences: preferences, openSettings: openSettings)
      return [
        .action("Automatic", checked: selected == nil) { onPick(nil) },
        .separator,
      ] + menu.entries(kind: kind, purpose: purpose, selected: selected) { onPick($0) }
    }
    .accessibilityLabel(modelLabel)
    .help(selected?.modelID ?? (isVideo ? "Send instructions directly to Film Studio" : "Use the default model for this step"))
  }
}

extension SplitMovePreview: Identifiable {
  var id: UUID { step.id }
}

// MARK: - Dedicated Full-Height Sheets for Flow CUD Actions

struct AddStepSheet: View {
  @Environment(\.dismiss) private var dismiss
  let targetBranch: PublishingPlatform?
  let allowsSplit: Bool
  let onSelect: (StepKind) -> Void
  @State private var searchText = ""

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Add Step")
            .font(.headline)
          Text(targetBranch.map { "Adding to \($0.displayName) branch" } ?? "Adding to Shared workflow")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        TextField("Search", text: $searchText)
          .textFieldStyle(.roundedBorder)
          .frame(width: 180)
      }
      .padding(18)

      Divider()

      List {
        ForEach(StepCategory.allCases) { category in
          let kinds = StepKind.addableKinds.filter { kind in
            kind.category == category
              && (targetBranch == nil && allowsSplit || kind != .splitByPlatform)
              && (searchText.trimmed.isEmpty || kind.title.localizedCaseInsensitiveContains(searchText) || kind.subtitle.localizedCaseInsensitiveContains(searchText))
          }
          if !kinds.isEmpty {
            Section(category.displayName) {
              ForEach(kinds) { kind in
                Button {
                  onSelect(kind)
                  dismiss()
                } label: {
                  HStack(spacing: 12) {
                    Image(systemName: kind.symbolName)
                      .foregroundStyle(Color.accentColor)
                      .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                      Text(kind.title).font(.callout.weight(.medium))
                      Text(kind.subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                  }
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 3)
              }
            }
          }
        }
      }

      Divider()

      HStack {
        Spacer()
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(14)
    }
    .frame(minWidth: 460, minHeight: 500)
  }
}

struct CreateFlowSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var summary = ""
  @State private var selectedPlatforms: Set<PublishingPlatform> = [.x, .linkedin]
  @State private var includeTranslation = false
  @State private var translateBeforeSplit = true
  @State private var languageCode = "ja"
  let onCreate: (String, String, [PublishingPlatform], Bool, String?) -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Create Reusable Flow").font(.headline)
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(18)

      Divider()

      Form {
        TextField("Flow Name", text: $name)
        TextField("Description", text: $summary)
        Section("Target Platforms") {
          ForEach(PublishingPlatform.allCases) { platform in
            Toggle(platform.displayName, isOn: Binding(
              get: { selectedPlatforms.contains(platform) },
              set: { checked in
                if checked { selectedPlatforms.insert(platform) } else { selectedPlatforms.remove(platform) }
              }
            ))
          }
        }
        Section("Translation Timing") {
          Toggle("Include translation step", isOn: $includeTranslation)
          if includeTranslation {
            Picker("Language", selection: $languageCode) {
              ForEach(Language.all) { lang in Text(lang.name).tag(lang.code) }
            }
            Picker("Order", selection: $translateBeforeSplit) {
              Text("Translate first (Shared terminology)").tag(true)
              Text("Rewrite first (Per-platform localization)").tag(false)
            }
          }
        }
      }
      .formStyle(.grouped)

      Divider()

      HStack {
        Spacer()
        Button("Create Flow") {
          onCreate(
            name,
            summary,
            PublishingPlatform.allCases.filter { selectedPlatforms.contains($0) },
            translateBeforeSplit,
            includeTranslation ? languageCode : nil
          )
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .disabled(name.trimmed.isEmpty || selectedPlatforms.isEmpty)
        .keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(minWidth: 480, minHeight: 520)
  }
}

struct MoveAcrossSplitSheet: View {
  @Environment(\.dismiss) private var dismiss
  let preview: SplitMovePreview
  let onConfirm: (Set<PublishingPlatform>) -> Void
  @State private var selectedPlatforms: Set<PublishingPlatform> = []

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Move “\(preview.step.displayLabel)” below Split?")
          .font(.headline)
        Spacer()
      }
      .padding(18)

      Divider()

      VStack(alignment: .leading, spacing: 14) {
        Text("Translation will run separately for each selection. Branches not selected will stop receiving the shared translation and keep their original language.")
          .font(.callout)
          .foregroundStyle(.secondary)

        VStack(alignment: .leading, spacing: 8) {
          ForEach(preview.branchImpacts) { impact in
            Toggle(isOn: Binding(
              get: { selectedPlatforms.contains(impact.platform) },
              set: { checked in
                if checked { selectedPlatforms.insert(impact.platform) } else { selectedPlatforms.remove(impact.platform) }
              }
            )) {
              HStack {
                Text(impact.platform.displayName).font(.callout.weight(.medium))
                Spacer()
                Text(selectedPlatforms.contains(impact.platform)
                  ? (preview.step.targetLanguageCode.map { Language.named(code: $0).name } ?? preview.step.title)
                  : "Keep original language")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))

        VStack(spacing: 6) {
          HStack {
            Text("Translation requests").foregroundStyle(.secondary)
            Spacer()
            Text("\(preview.beforeRequestCount) → \(selectedPlatforms.count)").monospacedDigit().fontWeight(.semibold)
          }
          HStack {
            Text("Affected branches").foregroundStyle(.secondary)
            Spacer()
            Text("\(preview.affectedBranches.count)").monospacedDigit().fontWeight(.semibold)
          }
        }
        .font(.callout)

        Spacer()
      }
      .padding(18)

      Divider()

      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Move into Branches") {
          onConfirm(selectedPlatforms)
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(minWidth: 460, minHeight: 400)
    .onAppear {
      selectedPlatforms = Set(preview.branchImpacts.filter(\.includeStep).map(\.platform))
    }
  }
}

struct FlowVersionsSheet: View {
  @Environment(\.dismiss) private var dismiss
  let workflow: Workflow
  let onRestore: (WorkflowVersion) -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("\(workflow.name) · Version History").font(.headline)
        Spacer()
        Button("Done") { dismiss() }
      }
      .padding(18)
      Divider()

      List(workflow.sortedVersions) { version in
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
              Text("Version \(version.versionNumber)").font(.headline)
              if version.versionNumber == workflow.currentVersionNumber {
                Text("CURRENT")
                  .font(.caption2.weight(.semibold))
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(Color.accentColor.opacity(0.16), in: Capsule())
                  .foregroundStyle(Color.accentColor)
              }
            }
            Text(version.changeNote.isEmpty ? version.orderedStepSummary : version.changeNote)
              .font(.callout)
              .foregroundStyle(.secondary)
            Text("\(version.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(version.steps.count) steps")
              .font(.caption2)
              .foregroundStyle(.tertiary)
          }
          Spacer()
          if version.versionNumber != workflow.currentVersionNumber {
            Button("Restore as v\(workflow.currentVersionNumber + 1)") {
              onRestore(version)
              dismiss()
            }
            .buttonStyle(.bordered)
          }
        }
        .padding(.vertical, 4)
      }
    }
    .frame(minWidth: 500, minHeight: 420)
  }
}

struct FactCheckReviewSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(StudioController.self) private var studio
  let references: [ResearchReference]

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Fact Check · \(references.count) claims found").font(.headline)
        Spacer()
        Button("Done") { dismiss() }
      }
      .padding(18)
      Divider()

      if references.isEmpty {
        ContentUnavailableView("No Claims Recorded Yet", systemImage: "checkmark.shield", description: Text("Run a flow with Find References or Fact Check to inspect claim verification here."))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(references) { ref in
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Label(ref.status.displayName, systemImage: ref.status.symbolName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ref.status == .supported ? .green : .orange)
              Spacer()
              if ref.introducedByRewrite {
                Text("Introduced by Rewrite")
                  .font(.caption2)
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(Color.orange.opacity(0.15), in: Capsule())
              }
            }
            Text(ref.claimText).font(.callout.weight(.medium))
            Text(ref.summary).font(.caption).foregroundStyle(.secondary)
            if !ref.supportingPassage.isEmpty {
              Text("“\(ref.supportingPassage)”").font(.callout).textSelection(.enabled)
            }

            HStack(spacing: 10) {
              if let url = URL(string: ref.sourceURL), EvidenceClient.isWebLink(url) {
                Link("View Source", destination: url).font(.caption)
              }
              if ref.status == .conflicting, let conflict = ref.conflictingPassage {
                Text("Conflict: \(conflict)").font(.caption2).foregroundStyle(.orange)
              }
              Spacer()
              if ref.requiresAttention {
                Button("Mark Reviewed") {
                  ref.isResolved = true
                  if let run = studio.activeRun, run.id == ref.runID {
                    for post in studio.compositions(for: run.id) where !post.isLockedAfterPublish {
                      post.unresolvedClaimCount = run.warningCount(for: post.platform, references: references)
                    }
                  }
                  try? studio.context.save()
                  studio.reloadAll()
                  studio.showOverlay("Claim reviewed", symbol: "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
              }
            }
          }
          .padding(.vertical, 6)
        }
      }
    }
    .frame(minWidth: 540, minHeight: 460)
  }
}
