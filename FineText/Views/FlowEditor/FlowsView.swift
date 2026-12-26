import AppKit
import SwiftUI

/// Saved Flows library + Visual Flow Editor with shared/branched steps, move-across-split confirmation,
/// Fact Check review panel, and Film Studio cloud/local step recovery.
struct FlowsView: View {
  @Environment(StudioController.self) private var studio
  @Environment(ProviderStore.self) private var providers
  @Environment(\.openWindow) private var openWindow
  @State private var mode: FlowViewMode = .editor
  @State private var draftSteps: [WorkflowStepDefinition] = []
  @State private var hasUnsavedChanges = false

  // Sheets
  @State private var showCreateFlowSheet = false
  @State private var duplicateSource: Workflow?
  @State private var insertion: StepInsertion?
  @State private var editingStep: WorkflowStepDefinition?
  @State private var destinationWithoutRewrite: WorkflowGraphBuilder.Branch?
  @State private var pendingRewrite: WorkflowStepDefinition?
  @State private var destinationEditor: DestinationEditor?
  @State private var contentEditor: ContentEditor?
  @State private var pendingComposer: ContentEditor?

  private struct ContentEditor: Identifiable {
    let plan: PostPlan
    /// The card's lane with a new Compose Post step in place. Nil when editing an existing post.
    var adding: [WorkflowStepDefinition]?
    var id: PostPlan.ID { plan.id }
  }

  private struct DestinationEditor: Identifiable {
    let step: WorkflowStepDefinition
    var addingRewrite = false
    var id: UUID { step.id }
  }
  @State private var pendingRemoval: WorkflowStepDefinition?
  @State private var pendingDeleteBranch: WorkflowGraphBuilder.Branch?
  @State private var showInspector = true
  @State private var inspectorTab: StepInspectorTab = .setup
  @State private var pendingSavedRerun: WorkflowStepDefinition?
  @State private var viewingChat: AgentActivity.Key?

  private struct StepInsertion: Identifiable {
    let id = UUID()
    let branch: PublishingPlatform?
    var after: UUID?
    var cardTitle: String?
  }
  @State private var showVersionsSheet = false
  @State private var pendingSplitMove: SplitMovePreview?
  @State private var pendingConsolidation: ConsolidationCheck?
  @State private var reviewing: StepResult?
  @State private var showFactCheckSheet = false
  @State private var pendingDeleteWorkflow: Workflow?
  @State private var pendingFlow: Workflow?
  @State private var validationWarning: String?

  enum FlowViewMode: String, CaseIterable, Identifiable {
    case editor = "Flow Editor"
    case library = "Saved Flows"
    var id: String { rawValue }
  }

  var body: some View {
    workspace
    .sheet(isPresented: $showCreateFlowSheet) {
      CreateFlowSheet { name, summary, platforms, custom, translateFirst, lang in
        _ = studio.createWorkflow(name: name, summary: summary, platforms: platforms, customChoices: custom, translateBeforeSplit: translateFirst, languageCode: lang)
        loadStepsFromSelectedWorkflow()
        mode = .editor
      }
    }
    .sheet(item: $duplicateSource) { source in
      let includesEdits = hasUnsavedChanges && source.id == studio.selectedWorkflow?.id
      DuplicateFlowSheet(source: source, includesEdits: includesEdits,
                         name: source.suggestedCopyName(in: studio.activeWorkflows)) { name in
        let steps = includesEdits ? draftSteps : source.currentVersion?.steps ?? []
        if studio.duplicateWorkflow(source, named: name, steps: steps) {
          mode = .editor
        }
      }
    }
    .sheet(item: $editingStep) { step in
      EditStepSheet(step: step, location: stepLocation(step), siblings: siblings(of: step),
                    connections: WorkflowGraphBuilder.connections(for: step, in: draftSteps)) { updated in
        updateStep(updated)
        studio.selectedStepID = updated.id
        studio.showOverlay("Updated \(updated.displayLabel)", symbol: "checkmark.circle")
      }
    }
    .sheet(item: $destinationWithoutRewrite) { branch in
      AliasSheet(title: "Edit Destination", label: "Platform", defaultName: branch.platform.displayName,
                 alias: branch.alias, hint: "This name appears in the flow and in Composer.") { name in
        WorkflowGraphBuilder.setAlias(name, for: branch, in: &draftSteps)
        hasUnsavedChanges = true
        studio.showOverlay("Updated \(branch.platform.displayName) alias", symbol: "checkmark.circle")
      }
    }
    .sheet(item: $destinationEditor) { editor in
      let card = editorBranches.first { $0.steps.contains(editor.step) }
      RewriteDestinationSheet(step: editor.step, name: editor.step.customPlatform == nil ? card?.alias ?? "" : editor.step.alias ?? "", steps: draftSteps,
                              addingRewrite: editor.addingRewrite) { step, name in
        saveDestination(step, name: name, card: card)
      }
    }
    .sheet(item: $contentEditor) { editor in
      PostContentSheet(title: editor.adding == nil ? "Edit Compose Post" : "Add Compose Post",
                       plan: editor.plan, adding: editor.adding != nil, location: stepLocation) { content, name in
        savePostContent(content, name: name, editor: editor)
      }
    }
    .sheet(item: $insertion, onDismiss: {
      if let step = pendingRewrite {
        pendingRewrite = nil
        destinationEditor = DestinationEditor(step: step, addingRewrite: true)
      }
      if let editor = pendingComposer {
        pendingComposer = nil
        contentEditor = editor
      }
    }) { target in
      AddStepSheet(targetBranch: target.branch, cardTitle: target.cardTitle,
                   previous: previousStep(at: target), allowsSplit: !hasSplit && target.after == nil,
                   allowsComposePost: card(at: target).map { !$0.isPrefix } ?? false,
                   postParts: postParts(at: target)) { kind, part, depends in
        if let part {
          insertPostPart(part, dependsOnPrevious: depends, at: target)
        } else {
          insertStep(kind: kind, dependsOnPrevious: depends, at: target)
        }
      }
    }
    .alert("Your edits can’t be added to this run", isPresented: Binding(
      get: { pendingSavedRerun != nil },
      set: { if !$0 { pendingSavedRerun = nil } }
    ), presenting: pendingSavedRerun) { step in
      Button(hasUnsavedChanges ? "Save & Run Entire Flow" : "Run Entire Flow", action: runEntireFlow)
      Button("Cancel", role: .cancel) {}
    } message: { step in
      Text("The draft or earlier steps changed since version \(editorRun?.workflowVersionNumber ?? 1) ran. Run the entire flow to use your changes to “\(step.displayLabel)”.")
    }
    .confirmationDialog(
      removalTitle,
      isPresented: Binding(
        get: { pendingRemoval != nil },
        set: { if !$0 { pendingRemoval = nil } }
      ),
      titleVisibility: .visible,
      presenting: pendingRemoval
    ) { step in
      let item = removalIDs(for: step).count > 1 ? "Post" : "Step"
      Button(hasUnsavedChanges ? "Remove \(item) and Save Changes" : "Remove \(item)", role: .destructive) { removeStep(step) }
      Button("Cancel", role: .cancel) {}
    }
    .confirmationDialog(
      "Delete \(pendingDeleteBranch?.title ?? "") from this flow?",
      isPresented: Binding(
        get: { pendingDeleteBranch != nil },
        set: { if !$0 { pendingDeleteBranch = nil } }
      ),
      titleVisibility: .visible,
      presenting: pendingDeleteBranch
    ) { branch in
      Button(hasUnsavedChanges ? "Delete and Save Changes" : "Delete", role: .destructive) {
        deleteBranch(branch)
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("Only this card and its steps will be removed. Other destinations, previous versions and existing posts are preserved.")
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
        if let run = editorRun {
          for stepID in result.affectedStepIDs {
            if let existing = run.result(for: stepID), existing.state == .completed {
              existing.state = .outdated
            }
          }
          try? studio.context.save()
        }
        studio.showOverlay("Moved \(preview.step.displayLabel) into \(selectedPlatforms.count) branch(es)", symbol: "arrow.triangle.branch")
      }
    }
    .sheet(item: $viewingChat) { key in
      AgentActivityView(key: key, title: draftSteps.first { $0.id == key.stepID }?.displayLabel ?? "Agent Chat")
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

  /// Kept apart from `body` so the compiler can type-check its long list of sheets and dialogs.
  private var workspace: some View {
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
    .modifier(FlowPickerToolbar(pendingFlow: $pendingFlow, hasUnsavedChanges: hasUnsavedChanges,
                                onSelect: selectFlow, onSave: { saveChanges() }, onBrowse: { mode = .library }))
    .onAppear { loadStepsFromSelectedWorkflow() }
    .onChange(of: studio.selectedWorkflow?.id) { loadStepsFromSelectedWorkflow() }
    .onChange(of: studio.selectedWorkflow?.currentVersionNumber) {
      if !hasUnsavedChanges { loadStepsFromSelectedWorkflow() }
    }
  }

  private var editorRun: WorkflowRun? {
    guard let run = studio.activeRun, run.draftID == studio.activeDraft?.id,
          run.workflowID == studio.selectedWorkflow?.id else { return nil }
    return run
  }

  private var readyDestinationCount: Int {
    guard let run = editorRun else { return 0 }
    return studio.compositions(for: run.id).filter { composition in
      let ids = run.destinationStepIDs(for: composition)
      return run.stepResults.allSatisfy { result in
        if !ids.contains(result.stepID) { return true }
        return result.state == .completed || result.state == .skipped
      }
    }.count
  }

  private var canContinueRun: Bool {
    !studio.isExecutingFlow && studio.storageHealth.isPersistent
  }

  private var usingCurrentSettings: Bool {
    !hasUnsavedChanges && editorRun?.workflowVersionNumber == studio.selectedWorkflow?.currentVersionNumber
  }

  private func continueRun(_ run: WorkflowRun, scope: WorkflowExecutionScope) {
    guard canContinueRun, !hasUnsavedChanges || saveChanges() else { return }
    Task { await studio.resumeRun(run, scope: scope) }
  }

  private var pendingExtension: WorkflowExecutionEngine.FlowExtension? {
    guard let run = editorRun, let draft = studio.activeDraft, let workflow = studio.selectedWorkflow else { return nil }
    return WorkflowExecutionEngine.flowExtension(for: run, draft: draft, workflow: workflow, steps: draftSteps)
  }

  /// Edited settings that can join the current run. Checked only when a rerun is requested or shown.
  private func canApplyEdits(to run: WorkflowRun) -> Bool {
    guard let draft = studio.activeDraft, let workflow = studio.selectedWorkflow else { return false }
    return WorkflowExecutionEngine.flowExtension(for: run, draft: draft, workflow: workflow, steps: draftSteps,
                                                 allowingEdits: true) != nil
  }

  private var topHeader: some View {
    let wf = studio.selectedWorkflow
    let run = editorRun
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
        if let run, run.workflowID == wf.id {
          let count = mode == .editor ? pendingExtension?.added.count ?? 0 : 0
          Text(count > 0 ? "\(count) new step\(count == 1 ? "" : "s")" : "\(run.status.displayName) · \(run.completedStepCount)/\(run.totalActiveStepCount)")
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
        if let run, studio.executingRun?.id == run.id {
          Button("Pause", systemImage: "pause.fill") { studio.pauseActiveRun() }
            .disabled(studio.isStoppingFlow)
            .help("Pause when running steps finish")
        } else if let run, [.paused, .stopped, .failed, .interrupted].contains(run.status) {
          Button(hasUnsavedChanges ? "Save & Resume" : "Resume", systemImage: "play.fill") {
            continueRun(run, scope: .resume)
          }
          .disabled(!canContinueRun)
          .help("Use the latest flow settings and reuse completed steps with unchanged inputs")
        }
        if hasUnsavedChanges {
          Text("Unsaved changes")
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Button("Save Flow") { _ = saveChanges() }
          .buttonStyle(.borderedProminent)
          .disabled(!hasUnsavedChanges || wf == nil)

        if let wf {
          flowActionsMenu(wf) { duplicateButton(wf) }
        }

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

  private func duplicateButton(_ workflow: Workflow) -> some View {
    Button("Duplicate…", systemImage: "plus.square.on.square") {
      duplicateSource = workflow
    }
    .disabled(workflow.currentVersion == nil || (hasUnsavedChanges && studio.selectedWorkflow?.id != workflow.id))
    .help("Duplicate Flow")
  }

  private func flowActionsMenu(_ workflow: Workflow, @ViewBuilder leading: () -> some View = { EmptyView() }) -> some View {
    Menu {
      leading()
      Button("Versions", systemImage: "clock.arrow.circlepath") {
        showVersionsSheet = true
      }
      Divider()
      Button("Delete Flow…", systemImage: "trash", role: .destructive) {
        pendingDeleteWorkflow = workflow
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

  /// Asks before a switch would drop unsaved steps.
  private func selectFlow(_ workflow: Workflow) {
    guard workflow.id != studio.selectedWorkflow?.id else { return }
    if hasUnsavedChanges {
      pendingFlow = workflow
    } else {
      studio.selectedWorkflowID = workflow.id
    }
  }

  private var savedFlowsLibrary: some View {
    HSplitView {
      List(selection: Binding(
        get: { studio.selectedWorkflow?.id },
        set: { id in
          if let flow = studio.activeWorkflows.first(where: { $0.id == id }) { selectFlow(flow) }
        }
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
              duplicateButton(wf)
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
        let branches = WorkflowGraphBuilder.branches(for: branchPlatforms(in: steps), in: steps)
        VStack(spacing: 0) {
          savedFlowHeader(wf)
          Divider()
          WorkflowGraphView(steps: steps, branches: branches, addStep: nil) { row in
            let step = row.definition
            HStack(spacing: 4) {
              if let number = row.number { StepNumber(step: step, number: number) }
              stepLabel(row, branches: branches, in: steps)
            }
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
          guard let draft = studio.activeDraft else { return }
          draft.selectedWorkflowID = wf.id
          draft.selectedWorkflowVersionNumber = wf.currentVersionNumber
          draft.enabledPlatforms = wf.targetPlatforms
          studio.saveDraft(draft, successMessage: "Applied \(wf.name) to \(draft.displayTitle)")
        }
        .buttonStyle(.borderedProminent)
        .disabled(studio.activeDraft == nil)
        .help(studio.activeDraft == nil ? "Create a draft to use this flow" : "Apply this flow to the selected draft")

        Button("Edit") {
          loadStepsFromSelectedWorkflow()
          mode = .editor
        }
        .buttonStyle(.bordered)

        duplicateButton(wf)

        flowActionsMenu(wf)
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

        let branches = editorBranches
        WorkflowGraphView(steps: draftSteps, branches: branches, selectedStepID: studio.selectedStepID, addStep: addStep,
                          editDestination: editDestination, editContent: { contentEditor = ContentEditor(plan: $0) }, addPost: addPost, addPlatform: addPlatform,
                          deleteBranch: { pendingDeleteBranch = $0 }) { row in
          stepNode(row, branches: branches)
        }

        Divider()

        // Bottom status & CTA bar (matching Section 2 Step 4 mockup)
        HStack {
          let readyCount = readyDestinationCount
          let flaggedCount = editorRun.map { run in studio.researchReferences.filter { $0.runID == run.id && $0.requiresAttention }.count } ?? 0

          if flaggedCount == 0 {
            Text("\(readyCount) destination\(readyCount == 1 ? "" : "s") ready")
              .font(.callout)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          } else {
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

          if let run = editorRun, !run.retryableFailures.isEmpty {
            Button(hasUnsavedChanges ? "Save & Retry" : run.retryableFailures.count == 1 ? "Retry Failed Step" : "Retry Failed Steps",
                   systemImage: "arrow.clockwise.circle") {
              continueRun(run, scope: .failedOnly)
            }
            .disabled(!canContinueRun)
            .help("Retry failed steps and their dependencies using the latest flow settings")
          }

          runActions

          if let run = editorRun,
             let pending = run.currentResults.first(where: { $0.state == .needsReview && $0.correctionMarkup != nil }) {
            Button("Review Suggestions…") { reviewing = pending }
              .buttonStyle(.borderedProminent)
              .disabled(studio.isExecutingFlow)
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

  @ViewBuilder
  private var runActions: some View {
    if let run = editorRun, let plan = pendingExtension {
      Menu {
        Button(hasUnsavedChanges ? "Save & Rerun Entire Flow" : "Rerun Entire Flow",
               systemImage: "arrow.clockwise", action: runEntireFlow)
      } label: {
        Label(hasUnsavedChanges ? "Save & Run Incomplete Steps" : "Run Incomplete Steps", systemImage: "play.fill")
      } primaryAction: {
        guard !hasUnsavedChanges || saveChanges() else { return }
        Task { await studio.resumeRun(run, scope: .incomplete) }
      }
      .disabled(studio.isExecutingFlow || !studio.storageHealth.isPersistent)
      .help(plan.outdated.isEmpty ? "Reuse completed steps and run what remains" :
              "Run incomplete steps and rerun steps affected by changed inputs")
    } else {
      Button(action: runEntireFlow) {
        Label(hasUnsavedChanges ? "Save & Run" : editorRun == nil ? "Run Flow" : "Rerun Flow",
              systemImage: editorRun == nil ? "play.fill" : "arrow.clockwise")
      }
      .buttonStyle(.bordered)
      .disabled(studio.isExecutingFlow || studio.activeDraft == nil || draftSteps.isEmpty)
    }
  }

  private func runEntireFlow() {
    guard !hasUnsavedChanges || saveChanges() else { return }
    if let run = editorRun {
      studio.rerunRequest = WorkflowRerunRequest(run: run)
    } else {
      Task { await studio.runFlowForActiveDraft() }
    }
  }

  private var hasSplit: Bool {
    draftSteps.contains { $0.kind == .splitByPlatform }
  }

  private func inspect(_ step: WorkflowStepDefinition) {
    studio.selectedStepID = step.id
    showInspector = true
  }

  /// Counts from one within the step's card. The split has no number.
  private func stepNumber(_ step: WorkflowStepDefinition, branches: [WorkflowGraphBuilder.Branch],
                          in steps: [WorkflowStepDefinition]) -> Int? {
    cardSteps(for: step, branches: branches, in: steps).firstIndex(of: step).map { $0 + 1 }
  }

  private func cardSteps(for step: WorkflowStepDefinition, branches: [WorkflowGraphBuilder.Branch],
                         in steps: [WorkflowStepDefinition]) -> [WorkflowStepDefinition] {
    if let branch = branches.first(where: { $0.steps.contains(step) }) { return branch.steps }
    return steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
      .split { $0.kind == .splitByPlatform }.first { $0.contains(step) }.map(Array.init) ?? []
  }

  /// Names the card and position, such as “LinkedIn · Step 2”.
  private func stepLocation(_ step: WorkflowStepDefinition) -> String {
    let branches = editorBranches
    let card = branches.first { $0.steps.contains(step) }?.title ?? "Shared"
    return stepNumber(step, branches: branches, in: draftSteps).map { "\(card) · Step \($0)" } ?? card
  }

  private func stepLabel(_ row: GraphStep, branches: [WorkflowGraphBuilder.Branch],
                         in steps: [WorkflowStepDefinition], result: StepResult? = nil) -> some View {
    let step = row.definition
    let split = step.kind == .splitByPlatform
    return HStack(spacing: 8) {
      Image(systemName: result?.state.symbolName ?? step.kind.symbolName)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(result.map { $0.state.tint } ?? (split ? Color.accentColor : .secondary))
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        if split && step.stepAlias == nil {
          ViewThatFits(in: .horizontal) {
            Text(step.displayLabel).fixedSize()
            Text("Split")
          }
          .font(.callout.weight(.semibold))
        } else {
          Text(step.stepAlias ?? (step.alias == nil ? step.displayLabel : step.kind.title))
            .font(.callout.weight(.medium))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let result, result.state != .completed && result.state != .waiting {
          Text(result.state == .running ? result.progressLabel ?? result.state.displayName : result.state.displayName)
            .foregroundStyle(result.state.tint)
            .font(.caption)
            .lineLimit(2)
        } else if split {
          let count = branches.reduce(0) { $0 + WorkflowGraphBuilder.postPlans(for: $1, in: steps).count }
          Text("\(count) post\(count == 1 ? "" : "s")")
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if step.kind == .rewrite, step.targetLanguageCode != nil || step.wordLimit != nil {
          let language = step.targetLanguageCode.map { Language.named(code: $0).localizedName }
          let limit = step.wordLimit.map { "≤ \($0) \($0 == 1 ? "word" : "words")" }
          Text([language, limit].compactMap { $0 }.joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else if step.kind == .sendEmail {
          if let account = studio.accounts.emailAccount(id: step.emailAccountID) {
            Text("\(account.platform.displayName) · \(account.accountLabel)")
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          } else {
            Text(studio.accounts.contains(where: { $0.platform.isEmail }) ? "Choose email account" : "No email account")
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        } else if step.kind == .composePost {
          if step.stepAlias == nil, let platform = step.branchPlatform,
             let plan = WorkflowGraphBuilder.postPlan(platform: platform, postID: step.id, in: steps) {
            Text(plan.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        } else if step.kind == .exportCaptions {
          Text(step.captionFormat.title).font(.caption).foregroundStyle(.secondary)
        } else if step.kind == .generateVideo {
          Text(step.videoLabel)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else if step.kind == .generateNarrative && step.agentChoosesNarrative == true {
          Text("Agent decides").font(.caption).foregroundStyle(.secondary)
        } else if step.kind == .loop {
          let body = WorkflowGraphBuilder.loopBody(of: step, in: steps)
          Label(body.first.map { "From \($0.displayLabel)" } ?? "Choose where it starts", systemImage: "arrow.turn.left.up")
            .font(.caption)
            .foregroundStyle(body.isEmpty ? Color.orange : Color.accentColor)
            .lineLimit(1)
        } else if step.kind == .updateDraft, step.updateTarget != .input {
          Text(step.updateTarget == .new ? step.newDraftTitle ?? "Titled automatically"
               : studio.drafts.first { $0.id == step.targetDraftID }?.displayTitle ?? "Choose a draft")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else if step.kind.isAudioStep, let choice = step.audioSelection {
          Text(choice == WorkflowStepDefinition.automaticModel ? "Agent decides" : choice)
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        } else if let model = step.modelRef, step.kind.modelKind != nil {
          Text(providers.displayName(model))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        if let input = row.skippedInput {
          Label("From \(input == .splitByPlatform ? "split" : "draft")", systemImage: "arrow.turn.down.right")
            .font(.caption)
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, split ? 12 : 6)
    .frame(minHeight: 32)
    .contentShape(Rectangle())
  }

  private func stepNode(_ row: GraphStep, branches: [WorkflowGraphBuilder.Branch]) -> some View {
    let step = row.definition
    let selected = studio.selectedStepID == step.id
    let split = step.kind == .splitByPlatform
    let result = editorRun?.result(for: step.id)
    let shape = RoundedRectangle(cornerRadius: split ? 12 : 7)
    let movable = WorkflowGraphBuilder.movableSteps(for: step, in: draftSteps)
    let canMove = movable.count > 1 && movable.contains(step) && !studio.isExecutingFlow
    return InteractiveStep(canMove: canMove, move: { moveStep($0, to: step) }) { hovered in
      HStack(spacing: 4) {
        if let position = row.number {
          let number = StepNumber(step: step, number: position)
          if canMove {
            number
              .overlay {
                if hovered {
                  Image(systemName: "line.3.horizontal")
                    .font(.caption)
                    .frame(width: 20, height: 22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                }
              }
              .draggable(step.id.uuidString) { Label(step.displayLabel, systemImage: step.kind.symbolName).padding(8) }
              .help("Drag to reorder step \(position)")
          } else {
            number
          }
        }
        Button {
          inspect(step)
        } label: {
          stepLabel(row, branches: branches, in: draftSteps, result: result)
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
    }
    .contextMenu { stepActions(step) }
    .help(result.map { "\(step.displayLabel) · \($0.state.displayName)" } ?? step.displayLabel)
  }

  @ViewBuilder
  private func stepActions(_ step: WorkflowStepDefinition) -> some View {
    let card = editorBranches.first { $0.steps.contains(step) }
    let group = WorkflowGraphBuilder.movableSteps(for: step, in: draftSteps)
    let split = step.kind == .splitByPlatform
    Button("Edit Step…", systemImage: "pencil") { edit(step) }
    Button("Inspect Step", systemImage: "sidebar.right") { inspect(step) }
    if step.startsPost, step.branchPlatform != nil {
      Button("Edit Destination…", systemImage: "pencil") { editDestination(step) }
    }
    Button("Add Platform…", systemImage: "arrow.triangle.branch", action: addPlatform)
    if let run = editorRun, let result = run.result(for: step.id) {
      rerunButton(step: step, result: result, run: run)
    }
    if step.kind.outputType == .references {
      Button("Open Fact Check Claims…", systemImage: "checkmark.shield") { showFactCheckSheet = true }
    }
    Divider()
    if split {
      Button("Add Shared Step…", systemImage: "plus") { insertion = StepInsertion(branch: nil) }
      Menu("Add Step to Branch", systemImage: "arrow.triangle.branch") {
        ForEach(editorBranches) { branch in
          Button(branch.title, systemImage: branch.symbol) { addStep(branch) }
        }
      }
    } else {
      if step.kind.outputType == .video {
        Button("Export Captions", systemImage: StepKind.exportCaptions.symbolName) {
          insertStep(kind: .exportCaptions, dependsOnPrevious: true,
                     at: StepInsertion(branch: step.branchPlatform, after: step.id, cardTitle: card?.title))
        }
      }
      if step.isEditableVideo {
        Button("Translate Video Project…", systemImage: StepKind.translateVideo.symbolName) {
          insertStep(kind: .translateVideo, dependsOnPrevious: true,
                     at: StepInsertion(branch: step.branchPlatform, after: step.id, cardTitle: card?.title))
        }
      }
      Button("Add Step After…", systemImage: "plus") {
        insertion = StepInsertion(branch: step.branchPlatform, after: step.id, cardTitle: card?.title)
      }
    }

    if step.kind != .originalText && !split {
      if let index = group.firstIndex(of: step) {
        if index > 0 {
          Button("Move Up", systemImage: "arrow.up") { moveStep(step.id, to: group[index - 1]) }
            .disabled(studio.isExecutingFlow)
        }
        if index + 1 < group.count {
          Button("Move Down", systemImage: "arrow.down") { moveStep(step.id, to: group[index + 1]) }
            .disabled(studio.isExecutingFlow)
        }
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
      Button(removalIDs(for: step).count > 1 ? "Remove Post…" : "Remove Step…", systemImage: "trash", role: .destructive) { pendingRemoval = step }
      if let card, !card.isPrefix {
        Button("Delete \(card.title)…", systemImage: "trash", role: .destructive) { pendingDeleteBranch = card }
      }
    }
  }

  private func publishingAccountPicker(
    for step: WorkflowStepDefinition, platform: PublishingPlatform, destination: WorkflowGraphBuilder.Destination
  ) -> some View {
    let accounts = studio.accounts.filter { $0.platform == platform }
    let ids = destination.composer.map { [$0.id] } ?? Set(destination.publishingSteps.map(\.id))
    let name = destination.alias ?? platform.displayName
    let preferredID = destination.preferredAccountID
    let missing = preferredID != nil && !accounts.contains { $0.id == preferredID }
    return Section {
      Picker("Account", selection: Binding(
        get: { preferredID },
        set: { id in
          guard id != preferredID else { return }
          for index in draftSteps.indices where ids.contains(draftSteps[index].id) {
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
      .accessibilityLabel("\(name) publishing account")
      .help("Choose an account for \(name), or select one later in Composer.")
    } header: {
      Text("Publishing to \(name)")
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
        let result = editorRun?.result(for: step.id)
        VStack(alignment: .leading, spacing: 12) {
          StepInspectorHeader(step: step, location: stepLocation(step), state: result?.state, tab: $inspectorTab) {
            edit(step)
          }
          if step.kind.requiresFilmStudio || step.filmStudioImage == true || step.kind == .compose {
            FilmStudioInstallButton()
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 12)

        Group {
          switch inspectorTab {
          case .setup: stepSetup(step)
          case .result: stepResult(step, result: result)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id(step.id)
        .onChange(of: step.id, initial: true) {
          if result?.state.needsAttention == true { inspectorTab = .result }
          else if result == nil { inspectorTab = .setup }
        }
        .onChange(of: result?.state) { _, state in
          if state?.needsAttention == true { inspectorTab = .result }
        }

        stepActionBar(step, result: result)
      } else {
        ContentUnavailableView("No Step Selected", systemImage: "sidebar.right",
          description: Text("Select a step in the flow to see its settings and results."))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(.background.secondary.opacity(0.45))
    .accessibilityLabel("Step Inspector")
  }

  private func siblings(of step: WorkflowStepDefinition) -> [WorkflowStepDefinition] {
    draftSteps.filter { $0.id != step.id && $0.branchPlatform == step.branchPlatform }
  }

  private func updateStep(_ updated: WorkflowStepDefinition) {
    guard let index = draftSteps.firstIndex(where: { $0.id == updated.id }),
          draftSteps[index] != updated else { return }
    draftSteps[index] = updated
    hasUnsavedChanges = true
  }

  private func stepSetup(_ step: WorkflowStepDefinition) -> some View {
    Form {
      dependencies(of: step)

      StepConfiguration(step: Binding(
        get: { draftSteps.first { $0.id == step.id } ?? step },
        set: updateStep
      ), siblings: siblings(of: step), connectEmail: { studio.selectedDestination = .accounts })

      if let card = editorBranches.first(where: { !$0.isPrefix && $0.steps.contains(step) }),
         step.kind.writesText || step.kind.makesPostMedia {
        let plans = WorkflowGraphBuilder.postPlans(for: card, in: draftSteps)
        Section("Post content") {
          ForEach(plans) { plan in
            LabeledContent(plan.name, value: postUse(of: step, plan: plan))
          }
          PostContentButtons(plans: plans) { contentEditor = ContentEditor(plan: $0) }
          if plans.isEmpty {
            Text("This card adds nothing to Composer.").foregroundStyle(.secondary)
            Button("Add Compose Post…", systemImage: "plus") { addPost(card) }
          }
        }
      }

      if step.kind == .composePost, let platform = step.branchPlatform {
        if let plan = WorkflowGraphBuilder.postPlan(platform: platform, postID: step.id, in: draftSteps) {
          Section {
            LabeledContent("Name", value: plan.name)
            PostContentRows(plan: plan)
            Button("Edit Post Content…", systemImage: "text.below.photo") { contentEditor = ContentEditor(plan: plan) }
          } header: {
            Text("Composer post")
          } footer: {
            Text("Only Compose Post steps add posts to Composer. Add one for each post you want.")
          }
          if platform != .custom, plan.destination.rewrite?.publishURL == nil {
            publishingAccountPicker(for: step, platform: platform, destination: plan.destination)
          }
        } else {
          Label(WorkflowValidationError.invalidPostStep.localizedDescription, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
        }
      }

      if step.startsPost, let platform = step.branchPlatform {
        Section("Composer destination") {
          let card = editorBranches.first { $0.steps.contains(step) }
          LabeledContent("Alias", value: card?.alias ?? platform.displayName)
          if let url = step.publishURL {
            Text(url).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
          }
          Button("Edit Destination…", systemImage: "pencil") { editDestination(step) }
        }
      }

      if let platform = step.branchPlatform, platform != .custom, step.kind != .sendEmail, step.kind != .exportCaptions,
         let destination = WorkflowGraphBuilder.destinations(for: platform, in: draftSteps).first(where: {
           $0.publishingSteps.contains(step)
         }), destination.rewrite?.publishURL == nil,
         // Compose Post steps choose their own accounts.
         !destination.publishingSteps.contains(where: { $0.kind == .composePost }) {
        publishingAccountPicker(for: step, platform: platform, destination: destination)
      }
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
  }

  private func dependencies(of step: WorkflowStepDefinition) -> some View {
    let connections = WorkflowGraphBuilder.connections(for: step, in: draftSteps)
    return Section("Dependencies") {
      StepDependencyTrail(step: step, connections: connections, location: stepLocation, onSelect: inspect)
      if step.kind == .exportCaptions {
        if connections.input?.kind.outputType != .video {
          Label(WorkflowValidationError.invalidCaptionInput.localizedDescription, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.orange)
        }
      } else if step.kind == .translateVideo {
        if connections.input?.isEditableVideo != true {
          Label(WorkflowValidationError.invalidVideoInput.localizedDescription, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.orange)
        }
      } else if step.kind != .composePost, connections.canChooseInput, let previous = connections.previous {
        StepInputPicker(previous: previous, branch: step.branchPlatform, depends: Binding(
          get: { step.usesPreviousOutput },
          set: { value in
            guard let index = draftSteps.firstIndex(where: { $0.id == step.id }) else { return }
            draftSteps[index].dependsOnPrevious = value
            hasUnsavedChanges = true
          }
        ))
      }
    }
  }

  @ViewBuilder
  private func stepResult(_ step: WorkflowStepDefinition, result: StepResult?) -> some View {
    if let run = editorRun, let result {
      let (mainVideo, media) = result.inspectorMedia(from: studio.mediaAssets)

      Form {
        if let mainVideo {
          Section {
            StepMediaOutput(assets: [mainVideo])
            if let used = run.frozenSteps.first(where: { $0.id == step.id }),
               used.configurationFingerprint != step.configurationFingerprint {
              Label("This video uses earlier settings (\(used.videoLabel)). Rerun to apply your changes.", systemImage: "clock.arrow.circlepath")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }

        executionDetails(step: step, result: result, run: run)
          .disabled(studio.isExecutingFlow)

        if let loop = result.loopProgress {
          LoopPassesSection(loop: loop)
        }
        if step.kind == .updateDraft, result.state == .completed, let draft = updatedDraft(by: step, in: run) {
          Section("Draft") {
            LabeledContent("Saved to", value: draft.displayTitle)
            Button("Open Draft", systemImage: "doc.text") { studio.editDraft(draft) }
          }
        }

        if step.kind == .rewrite, let limit = run.frozenSteps.first(where: { $0.id == step.id })?.wordLimit {
          Section("Rewrite") {
            if !result.outputText.isEmpty {
              LabeledContent("Words", value: "\(RewriteWordLimit.count(result.outputText)) / \(limit)")
            }
            if let history = result.rewriteHistory {
              RewriteHistoryButton(history: history, finalText: result.outputText)
            }
          }
        }

        if step.kind == .composePost {
          Section("Post") {
            if let post = studio.compositions.first(where: { $0.runID == run.id && $0.rewriteStepID == step.id }) {
              LabeledContent("Name", value: post.destinationName)
              Button("Open Composer", systemImage: "paperplane") { studio.selectedDestination = .composer }
            } else {
              Text("The post appears in Composer once the outputs it uses are ready.").foregroundStyle(.secondary)
            }
          }
        }

        if step.kind == .exportCaptions {
          if result.state == .completed || result.state == .needsReview {
            Section("Caption files") {
              let format = run.frozenSteps.first { $0.id == step.id }?.captionFormat ?? step.captionFormat
              let files = media.first { $0.id == result.outputMediaAssetIDs.last }?.captionFiles(format) ?? []
              CaptionFileActions(files: files)
              if files.count < format.extensions.count {
                Label("A caption file is missing. Rerun this step to restore it.", systemImage: "exclamationmark.triangle")
                  .foregroundStyle(.orange)
              }
            }
          }
        } else if !media.isEmpty {
          Section("Media") {
            StepMediaOutput(assets: media)
          }
        }

        if step.kind != .exportCaptions && !result.outputText.isEmpty {
          Section {
            Text(result.outputText)
              .font(.callout)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          } header: {
            HStack {
              Text("Text")
              Spacer()
              Button("Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result.outputText, forType: .string)
                studio.showOverlay("Copied step output", symbol: "doc.on.doc")
              }
              .buttonStyle(.borderless)
              .controlSize(.small)
            }
          }
        }

        let film = savedFilmID(for: step)
        if step.kind.outputType == .references || film != nil {
          Section {
            if step.kind.outputType == .references {
              Button("Open Fact Check Claims…", systemImage: "checkmark.shield") { showFactCheckSheet = true }
            }
            if let film {
              Button("Show Project in Finder", systemImage: "folder") { studio.revealFilmStudioProject(film) }
                .help("Reveal the saved Film Studio project")
            }
          }
        }
      }
      .formStyle(.grouped)
      .scrollContentBackground(.hidden)
    } else {
      ContentUnavailableView {
        Label("No Result Yet", systemImage: "play.circle")
      } description: {
        Text("Run the flow to see what this step produces.")
      } actions: {
        if step.kind.outputType == .references {
          Button("Open Fact Check Claims…") { showFactCheckSheet = true }
        }
      }
    }
  }

  private func updatedDraft(by step: WorkflowStepDefinition, in run: WorkflowRun) -> ContentDraft? {
    // The run may have used other settings than the editor shows now.
    guard let used = run.frozenSteps.first(where: { $0.id == step.id }) else { return nil }
    return studio.drafts.first { draft in
      switch used.updateTarget {
      case .input: draft.id == run.draftID
      case .existing: draft.id == used.targetDraftID
      case .new: draft.sourceRunID == run.id && draft.sourceStepID == used.id
      }
    }
  }

  @ViewBuilder
  private func stepActionBar(_ step: WorkflowStepDefinition, result: StepResult?) -> some View {
    let chat = agentChatKey(for: step)
    let canRerun = result?.offersRerun == true
    if canRerun || step.isEditableVideo || chat != nil {
      Divider()
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          runActions(step)
          if let chat { agentChatButton(chat, step: step) }
        }
        VStack(alignment: .leading, spacing: 8) {
          runActions(step)
          if let chat { agentChatButton(chat, step: step) }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 18)
      .padding(.vertical, 12)
      .background(.bar)
    }
  }

  /// A step that talked to a model or agent in this session, or is doing so now.
  private func agentChatKey(for step: WorkflowStepDefinition) -> AgentActivity.Key? {
    guard let run = editorRun else { return nil }
    let key = AgentActivity.Key(runID: run.id, stepID: step.id)
    let activity = AgentActivity.shared
    return activity.isLive(key) || !activity.entries(for: key).isEmpty ? key : nil
  }

  private func agentChatButton(_ key: AgentActivity.Key, step: WorkflowStepDefinition) -> some View {
    let live = AgentActivity.shared.isLive(key)
    return Button {
      if step.isEditableVideo {
        openWindow(id: AppNavigation.videoAgentWindowID, value: VideoRefinementTarget(runID: key.runID, stepID: key.stepID))
      } else {
        viewingChat = key
      }
    } label: {
      Label(live ? "Live Agent Chat" : "Agent Chat", systemImage: "bubble.left.and.text.bubble.right")
        .symbolEffect(.pulse, isActive: live)
    }
    .buttonStyle(.bordered)
    .tint(live ? .green : nil)
    .help(step.isEditableVideo ? "Watch the video take shape next to the agent’s chat" : "See what this step asked the agent and how it replied")
  }

  @ViewBuilder private func runActions(_ step: WorkflowStepDefinition) -> some View {
    if let run = editorRun, let result = run.result(for: step.id), result.offersRerun {
      rerunButton(step: step, result: result, run: run)
        .buttonStyle(.bordered)
    }
    if step.isEditableVideo { refineButton(step) }
  }

  private func rerunButton(step: WorkflowStepDefinition, result: StepResult, run: WorkflowRun) -> some View {
    let recovering = result.externalJobID != nil && [.interrupted, .needsVerification].contains(result.state)
    let title = recovering ? "Check & Resume Job" : hasUnsavedChanges ? "Save & Rerun from Here" : "Rerun from Here"
    return Button(title, systemImage: "arrow.clockwise") {
      inspect(step)
      if !recovering && result.hasSavedOutput && step.kind != .sendEmail {
        guard !hasUnsavedChanges || saveChanges() else { return }
        studio.rerunRequest = WorkflowRerunRequest(run: run, step: step)
      } else if usingCurrentSettings || recovering {
        Task { await studio.resumeRun(run, scope: .step(step.id)) }
      } else if canApplyEdits(to: run) {
        guard !hasUnsavedChanges || saveChanges() else { return }
        Task { await studio.rerunWithEdits(run, from: step.id) }
      } else {
        pendingSavedRerun = step
      }
    }
    .disabled(studio.isExecutingFlow || !studio.storageHealth.isPersistent || !run.canRerunStep(step.id))
    .help("Choose how to update this result and review affected steps.")
  }

  private func refineButton(_ step: WorkflowStepDefinition) -> some View {
    let run = editorRun
    let video = VideoRefinement.editableVideo(in: run?.result(for: step.id), assets: studio.mediaAssets)
    return Button("Refine with Agent", systemImage: "sparkles") {
      guard let run else { return }
      openWindow(id: AppNavigation.videoAgentWindowID, value: VideoRefinementTarget(runID: run.id, stepID: step.id))
    }
    .buttonStyle(.bordered)
    .disabled(video == nil)
    .help(video == nil ? "Run this step first, then refine its video by chat" : "Chat with an agent to change this video")
  }

  private func savedFilmID(for step: WorkflowStepDefinition) -> String? {
    guard step.kind.requiresFilmStudio || step.kind == .generateImage || step.kind == .compose,
          let film = editorRun?.result(for: step.id)?.externalFilmID, !film.isEmpty else { return nil }
    return film
  }

  private func executionDetails(step: WorkflowStepDefinition, result: StepResult, run: WorkflowRun) -> some View {
    Section("Run") {
      LabeledContent("Status") {
        Label(result.state == .running ? result.progressLabel ?? result.state.displayName : result.state.displayName,
              systemImage: result.state.symbolName)
          .foregroundStyle(result.state.tint)
      }
      if let completed = result.completedAt {
        LabeledContent("Finished", value: completed.formatted(date: .abbreviated, time: .shortened))
      }
      if let cost = result.costUSD {
        LabeledContent("Cost") { Text(CostSummary.usd(cost)).monospacedDigit() }
      }
      if let model = result.modelID {
        if step.usesVideoModel {
          LabeledContent("Video model", value: model)
        } else if step.kind.isAudioStep {
          LabeledContent(step.isMusic ? "Music model" : "Narration", value: model)
        } else if step.kind == .generateNarrative {
          LabeledContent("Script model", value: model)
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

      if result.state == .interrupted || result.state == .needsVerification {
        if result.stepKind != .sendEmail, run.canRerunStep(step.id) {
          let hasJob = result.externalJobID != nil
          Text(hasJob
               ? "Check the existing job before requesting another render."
               : "Local rendering stopped before completion. Restarting will begin the render again.")
            .font(.caption)
            .foregroundStyle(.secondary)
          Button(hasJob ? "Check & Resume Job" : "Restart Locally") {
            Task { await studio.resumeRun(run, scope: .step(step.id)) }
          }
          .buttonStyle(.borderedProminent)
          .disabled(!canContinueRun || !usingCurrentSettings)
        }
      } else if result.state == .needsReview, step.kind == .sendEmail {
        let resolvedAccount = studio.accounts.emailAccount(id: step.emailAccountID)
        let resolvedSubject = EmailDeliveryService.resolveSubject(
          explicit: step.emailSubject,
          draftTitle: studio.activeDraft?.title ?? "",
          body: result.outputText
        )
        VStack(alignment: .leading, spacing: 6) {
          Text("Email preview")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
          if let resolvedAccount {
            Text("From: \(resolvedAccount.accountLabel) (\(resolvedAccount.platform.displayName))")
              .font(.caption)
          } else {
            Text("From: Choose a connected Gmail or Outlook account above")
              .font(.caption)
              .foregroundStyle(.orange)
          }
          Text("To: \((step.emailTo ?? "").trimmed.isEmpty ? "Not set" : (step.emailTo ?? "").trimmed)")
            .font(.caption)
          if let cc = step.emailCc?.trimmed, !cc.isEmpty {
            Text("Cc: \(cc)").font(.caption).foregroundStyle(.secondary)
          }
          if let bcc = step.emailBcc?.trimmed, !bcc.isEmpty {
            Text("Bcc: \(bcc)").font(.caption).foregroundStyle(.secondary)
          }
          Text("Subject: \(resolvedSubject)")
            .font(.caption.weight(.medium))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

        Button("Send Email & Continue") {
          studio.workflowEngine.approveEmailStep(in: run, stepID: step.id)
          Task { await studio.resumeRun(run) }
        }
        .buttonStyle(.borderedProminent)
        .disabled(studio.isExecutingFlow)
      } else if result.state == .needsReview, result.correctionMarkup != nil {
        Button("Review Suggestions…") { reviewing = result }
          .buttonStyle(.borderedProminent)
          .disabled(studio.isExecutingFlow)
      } else if result.state == .needsReview {
        Button("Approve & Continue") {
          studio.workflowEngine.approveReviewStep(in: run, stepID: step.id)
          Task { await studio.resumeRun(run) }
        }
        .buttonStyle(.borderedProminent)
      }

      if step.kind == .sendEmail, result.state == .completed, let messageID = result.externalJobID {
        VStack(alignment: .leading, spacing: 4) {
          Text("Delivery receipt")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
          if let sender = result.modelID, !sender.isEmpty {
            Text("Sent via \(sender)").font(.caption)
          }
          if let to = step.emailTo?.trimmed, !to.isEmpty {
            Text("To: \(to)").font(.caption).foregroundStyle(.secondary)
          }
          Text("Message ID: \(messageID)")
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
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

  private func saveChanges(steps: [WorkflowStepDefinition]? = nil, changeNote: String = "Edited workflow steps") -> Bool {
    guard let workflow = studio.selectedWorkflow else { return false }
    let updated = steps ?? draftSteps
    do {
      let edges = WorkflowGraphBuilder.deriveEdges(from: updated)
      _ = try WorkflowGraphValidator.topologicalOrder(steps: updated, edges: edges)
      validationWarning = nil
      guard studio.saveNewVersion(of: workflow, steps: updated, changeNote: changeNote) != nil else { return false }
      draftSteps = updated
      hasUnsavedChanges = false
      return true
    } catch {
      validationWarning = error.localizedDescription
      return false
    }
  }

  private func loadStepsFromSelectedWorkflow() {
    pendingDeleteBranch = nil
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
    // A media-only or sequential card can acquire a single rewrite later.
    if let branch, let split = updated.firstIndex(where: { $0.kind == .splitByPlatform }),
       let alias = updated[split].platformAliases?[branch.rawValue],
       ordered.filter(\.startsPost).count == 1,
       let rewrite = ordered.firstIndex(where: \.startsPost) {
      updated[split].setPlatformAlias(nil, for: branch)
      if ordered[rewrite].alias == nil { updated[offset + rewrite].destinationAlias = alias }
    }
    draftSteps = updated
    hasUnsavedChanges = true
  }

  private var editorBranches: [WorkflowGraphBuilder.Branch] {
    WorkflowGraphBuilder.branches(for: resolvedBranchPlatforms, in: draftSteps)
  }

  private func addStep(_ card: WorkflowGraphBuilder.Branch?) {
    insertion = StepInsertion(branch: card?.platform, after: card?.steps.last?.id, cardTitle: card?.title)
  }

  private func addPost(_ card: WorkflowGraphBuilder.Branch) {
    contentEditor = preparePost(WorkflowStepDefinition(kind: .composePost, branchPlatform: card.platform),
                                in: orderedSteps(in: card.platform),
                                at: StepInsertion(branch: card.platform, after: card.steps.last?.id, cardTitle: card.title))
  }

  private func editDestination(_ step: WorkflowStepDefinition) {
    destinationEditor = DestinationEditor(step: step)
  }

  private func editDestination(_ branch: WorkflowGraphBuilder.Branch) {
    if let rewrite = branch.rewrite {
      editDestination(rewrite)
    } else {
      destinationWithoutRewrite = branch
    }
  }

  private func addPlatform() {
    let platform = PublishingPlatform.socialPlatforms.first { !resolvedBranchPlatforms.contains($0) } ?? .x
    destinationEditor = DestinationEditor(step: WorkflowStepDefinition(kind: .rewrite, branchPlatform: platform))
  }

  private func saveDestination(_ step: WorkflowStepDefinition, name: String, card: WorkflowGraphBuilder.Branch?) {
    guard let platform = step.branchPlatform else { return }
    if let card {
      guard let index = draftSteps.firstIndex(where: { $0.id == step.id }) else { return }
      draftSteps[index] = step
      WorkflowGraphBuilder.setAlias(name, for: card, in: &draftSteps)
      hasUnsavedChanges = true
    } else {
      var step = step
      step.destinationAlias = name.isEmpty ? nil : name
      var platforms = resolvedBranchPlatforms
      if !platforms.contains(platform) { platforms.append(platform) }
      if let index = draftSteps.firstIndex(where: { $0.kind == .splitByPlatform }) {
        draftSteps[index].splitPlatforms = platforms
      } else {
        var shared = orderedSteps(in: nil)
        shared.append(WorkflowStepDefinition(kind: .splitByPlatform, splitPlatforms: platforms))
        updateGroup(shared, in: nil)
      }
      updateGroup(orderedSteps(in: platform) + [step], in: platform)
    }
    inspect(step)
    studio.showOverlay("Updated \(name.isEmpty ? platform.displayName : name) destination", symbol: "checkmark.circle")
  }

  private func previousStep(at target: StepInsertion) -> WorkflowStepDefinition? {
    // Steps read past Compose Post, which has no output of its own.
    let group = orderedSteps(in: target.branch)
    let end = group.firstIndex { $0.id == target.after }.map { $0 + 1 }
      ?? group.firstIndex { $0.kind == .splitByPlatform } ?? group.count
    return group[..<end].last { $0.kind != .composePost }
  }

  private func insertStep(kind: StepKind, dependsOnPrevious: Bool, at target: StepInsertion) {
    var group = orderedSteps(in: target.branch)
    var step = WorkflowStepDefinition(kind: kind, branchPlatform: target.branch, dependsOnPrevious: dependsOnPrevious)
    if kind == .rewrite, let platform = target.branch {
      step.customPlatform = group.first(where: { $0.id == target.after })?.customPlatform
        ?? group.last(where: \.startsPost)?.customPlatform
      step.presetID = step.customPlatform?.presetID ?? platform.defaultPresetID
      if group.contains(where: \.startsPost) {
        // Wait for the step picker to close before configuring the new rewrite.
        pendingRewrite = step
        return
      }
    }
    if kind == .composePost {
      // Configure the post before adding it. Cancelling leaves the flow as it was.
      // Wait for the step picker to close before opening another sheet.
      pendingComposer = preparePost(step, in: group, at: target)
      return
    }
    if kind.isTranslation {
      step.targetLanguageCode = "ja"
      step.title = step.defaultLabel
    }
    if kind == .splitByPlatform {
      step.splitPlatforms = resolvedBranchPlatforms.isEmpty ? [.x, .linkedin, .youtube] : resolvedBranchPlatforms
    }
    let after = group.firstIndex { $0.id == target.after }.map { $0 + 1 }
    if kind == .loop { step.loopStartID = previousStep(at: target)?.id }
    let index = after ?? group.firstIndex { $0.kind == .splitByPlatform } ?? group.count
    group.insert(step, at: index)
    updateGroup(group, in: target.branch)
    inspect(step)
    studio.showOverlay("Added \(step.displayLabel)", symbol: "plus.circle")
  }

  /// Opens on the new post without changing the flow, so cancelling leaves it as it was.
  private func preparePost(_ step: WorkflowStepDefinition, in group: [WorkflowStepDefinition], at target: StepInsertion) -> ContentEditor? {
    guard let platform = target.branch else { return nil }
    var step = step
    step.dependsOnPrevious = nil
    var lane = group
    lane.insert(step, at: group.firstIndex { $0.id == target.after }.map { $0 + 1 } ?? group.count)
    for index in lane.indices { lane[index].orderIndex = index }
    var preview = draftSteps.filter { $0.branchPlatform != platform } + lane
    WorkflowGraphBuilder.prepareComposer(step.id, in: &preview)
    guard let plan = WorkflowGraphBuilder.postPlan(platform: platform, postID: step.id, in: preview) else {
      studio.showOverlay(WorkflowValidationError.invalidPostStep.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
      return nil
    }
    return ContentEditor(plan: plan, adding: preview.filter { $0.branchPlatform == platform })
  }

  private func savePostContent(_ content: PostContent, name: String, editor: ContentEditor) {
    let plan = editor.plan
    guard let composer = plan.composer else { return }
    if let lane = editor.adding { updateGroup(lane, in: plan.platform) }
    guard let index = draftSteps.firstIndex(where: { $0.id == composer.id }) else { return }
    var step = draftSteps[index]
    step.postContent = content.isAutomatic ? nil : content
    if name.trimmed != step.postName ?? "" {
      step.title = step.kind.title
      step.setStepAlias(name)
    }
    guard editor.adding != nil || step != draftSteps[index] else { return }
    draftSteps[index] = step
    hasUnsavedChanges = true
    if editor.adding != nil { inspect(step) }
    let saved = WorkflowGraphBuilder.postPlan(platform: plan.platform, postID: step.id, in: draftSteps)?.name ?? step.displayLabel
    studio.showOverlay(editor.adding == nil ? "Updated \(saved)" : "Added \(saved) to Composer posts",
                       symbol: editor.adding == nil ? "checkmark.circle" : "plus.circle")
  }

  private func edit(_ step: WorkflowStepDefinition) {
    if step.kind == .composePost, let platform = step.branchPlatform,
       let plan = WorkflowGraphBuilder.postPlan(platform: platform, postID: step.id, in: draftSteps) {
      contentEditor = ContentEditor(plan: plan)
    } else {
      editingStep = step
    }
  }

  private func card(at target: StepInsertion) -> WorkflowGraphBuilder.Branch? {
    let cards = editorBranches.filter { $0.platform == target.branch }
    return cards.first { card in card.steps.contains { $0.id == target.after } } ?? cards.last
  }

  private func postParts(at target: StepInsertion) -> [PostPart] {
    guard let card = card(at: target), !card.isPrefix else { return [] }
    // Without a rewrite on the card, a regular one already belongs to this post.
    return (card.platform.usesTitle ? [.title] : []) + (card.rewrite == nil ? [] : [.alternate])
  }

  /// A named card treats each rewrite as another post. Post parts stay with the post they're added to.
  private func insertPostPart(_ part: PostPart, dependsOnPrevious: Bool, at target: StepInsertion) {
    guard let platform = target.branch else { return }
    var step = WorkflowStepDefinition(kind: .rewrite, branchPlatform: platform,
                                      presetID: part == .title && platform == .youtube ? "youtubeTitle" : platform.defaultPresetID,
                                      dependsOnPrevious: dependsOnPrevious)
    step.isPostPart = true
    if part == .title && platform == .flowcyBlog { step.instructions = "Return only one short blog title, without Markdown or body text." }
    step.setStepAlias(part.title)
    var group = orderedSteps(in: platform)
    group.insert(step, at: group.firstIndex { $0.id == target.after }.map { $0 + 1 } ?? group.count)
    updateGroup(group, in: platform)
    if part == .title, let card = editorBranches.first(where: { card in card.steps.contains { $0.id == step.id } }),
       let plan = WorkflowGraphBuilder.postPlans(for: card, in: draftSteps).first(where: { plan in
         plan.steps.contains { $0.id == step.id }
       }), plan.title == nil {
      var content = plan.content
      content.title = step.id
      WorkflowGraphBuilder.setPostContent(content, for: plan, in: &draftSteps)
    }
    inspect(step)
    studio.showOverlay("Added \(step.displayLabel)", symbol: "plus.circle")
  }

  private func postUse(of step: WorkflowStepDefinition, plan: PostPlan) -> String {
    let platform = plan.platform
    var uses: [String] = []
    if platform.usesTitle, plan.title?.id == step.id { uses.append("Title") }
    if plan.text?.id == step.id { uses.append(platform.textLabel) }
    if step.kind.makesPostMedia {
      if let media = plan.chosenMedia {
        if media.contains(where: { $0.id == step.id }) { uses.append("Media") }
      } else if plan.automaticMedia.contains(where: { $0.id == step.id }) {
        uses.append("Media (automatic)")
      }
    }
    return uses.isEmpty ? "Not used" : uses.joined(separator: ", ")
  }

  @discardableResult
  private func moveStep(_ id: UUID, to target: WorkflowStepDefinition) -> Bool {
    guard !studio.isExecutingFlow,
          let group = WorkflowGraphBuilder.reorderedGroup(moving: id, to: target, in: draftSteps),
          let moved = group.first(where: { $0.id == id }) else { return false }
    updateGroup(group, in: target.branchPlatform)
    inspect(moved)
    studio.showOverlay("Moved \(moved.displayLabel)", symbol: "arrow.up.arrow.down")
    return true
  }

  private func removalIDs(for step: WorkflowStepDefinition) -> Set<UUID> {
    guard let platform = step.branchPlatform, step.kind == .rewrite else { return [step.id] }
    let posts = WorkflowGraphBuilder.destinations(for: platform, in: draftSteps)
    guard posts.count > 1, let post = posts.first(where: { $0.rewriteID == step.id }) else { return [step.id] }
    return Set(post.publishingSteps.map(\.id))
  }

  private var removalTitle: String {
    guard let step = pendingRemoval else { return "" }
    let count = removalIDs(for: step).count
    if count > 1 {
      return "Remove “\(step.alias ?? step.branchPlatform?.displayName ?? step.displayLabel)” and all \(count) steps on its card?"
    }
    return "Remove “\(step.displayLabel)” from this flow?"
  }

  private func deleteBranch(_ branch: WorkflowGraphBuilder.Branch) {
    let remaining = WorkflowGraphBuilder.removingBranch(branch, from: draftSteps)
    guard remaining != draftSteps, saveChanges(steps: remaining, changeNote: "Deleted \(branch.title)") else { return }
    if !remaining.contains(where: { $0.id == studio.selectedStepID }) {
      studio.selectedStepID = remaining.first?.id
    }
  }

  private func removeStep(_ step: WorkflowStepDefinition) {
    let ids = removalIDs(for: step)
    let group = orderedSteps(in: step.branchPlatform).filter { !ids.contains($0.id) }
    updateGroup(group, in: step.branchPlatform)
    if let selected = studio.selectedStepID, ids.contains(selected) {
      studio.selectedStepID = group.first?.id ?? orderedSteps(in: nil).first?.id
    }
    _ = saveChanges()
  }
}

/// Scrolling moves rows under the pointer. Keep that feedback local to the affected rows.
private struct InteractiveStep<Content: View>: View {
  let canMove: Bool
  let move: (UUID) -> Bool
  @ViewBuilder let content: (Bool) -> Content
  @State private var hovered = false
  @State private var targeted = false

  var body: some View {
    content(hovered)
      .overlay {
        if targeted && canMove {
          RoundedRectangle(cornerRadius: 7)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        }
      }
      .dropDestination(for: String.self) { items, _ in
        guard canMove, let item = items.first, let id = UUID(uuidString: item) else { return false }
        return move(id)
      } isTargeted: { targeted = $0 }
      .onHover { hovered = $0 }
  }
}

struct RewritePresetPickers: View {
  let presets: RewritePresets
  let shared: Bool
  let selectPreset: (String?) -> Void
  @Binding var toneRaw: String?

  var body: some View {
    Picker(presets.isCustom ? "Variant" : "Preset", selection: Binding(
      get: { presets.selected?.id },
      set: { selectPreset($0) }
    )) {
      if shared || presets.choices.isEmpty {
        Text("General").tag(nil as String?)
      }
      ForEach(presets.choices) { entry in
        Text(presets.label(for: entry)).tag(Optional(entry.id))
      }
    }
    .disabled(!shared && presets.choices.count <= 1)

    Picker("Tone", selection: $toneRaw) {
      Text("Default (\(presets.defaultTone.title))").tag(nil as String?)
      ForEach(Tone.allCases) { tone in
        Text(tone.title).tag(Optional(tone.rawValue))
      }
    }
  }
}

struct RewriteWordLimitField: View {
  @Binding var limit: Int?
  @State private var invalidEntry: String?

  var body: some View {
    TextField("Word limit", text: Binding(
      get: { invalidEntry ?? limit.map(String.init) ?? "" },
      set: { raw in
        let text = raw.trimmed
        if text.isEmpty {
          limit = nil
          invalidEntry = nil
        } else if let value = Int(text), value > 0 {
          limit = value
          invalidEntry = nil
        } else {
          // Keep the user's entry visible and block saving until it is corrected.
          limit = 0
          invalidEntry = raw
        }
      }
    ), prompt: Text("No limit"))
    .monospacedDigit()
    .help("Clear to remove the limit. Rewrite tries up to \(RewriteWordLimit.maxAttempts) times.")
    .onChange(of: limit) { _, newValue in
      if newValue != 0 { invalidEntry = nil }
    }
    if let limit, limit < 1 {
      Text(WorkflowValidationError.invalidWordLimit.localizedDescription)
        .font(.caption)
        .foregroundStyle(.red)
    }
  }
}

struct RewriteHistoryButton: View {
  let history: RewriteHistory
  let finalText: String
  @State private var showing = false
  @State private var selection = 0
  @State private var showInput = false

  var body: some View {
    Button("Compare attempts…", systemImage: "rectangle.split.2x1") {
      selection = max(0, history.attempts.count - 1)
      showInput = false
      showing = true
    }
    .sheet(isPresented: $showing) {
      let drafts = history.attempts + (finalText.isEmpty ? [] : [finalText])
      VStack(spacing: 0) {
        HStack {
          Text("Rewrite attempts").font(.headline)
          Spacer()
          Button("Done") { showing = false }.keyboardShortcut(.defaultAction)
        }
        .padding()
        Divider()
        HStack(spacing: 0) {
          column(showInput ? history.input ?? history.original : history.original) {
            if history.input != nil {
              Picker("Source", selection: $showInput) {
                Text("Original text").tag(false)
                Text("Rewrite input").tag(true)
              }.labelsHidden()
            } else {
              Text("Original text").fontWeight(.medium)
            }
          }
          Divider()
          if drafts.indices.contains(selection) {
            let text = drafts[selection]
            let count = RewriteWordLimit.count(text)
            column(text) {
              Picker("Attempt", selection: $selection) {
                ForEach(drafts.indices, id: \.self) { index in
                  Text(index == history.attempts.count ? "Final rewrite" : "Attempt \(index + 1)").tag(index)
                }
              }.labelsHidden()
              Spacer()
              if let limit = history.limit {
                Text("\(count) / \(limit) words")
                  .monospacedDigit()
                  .foregroundStyle(count > limit ? .orange : .secondary)
              }
              if let limit = history.characterLimit {
                Text("\(text.count) / \(limit) characters")
                  .monospacedDigit()
                  .foregroundStyle(text.count > limit ? .orange : .secondary)
              }
            }
          }
        }
      }
      .frame(width: 760, height: 500)
    }
  }

  private func column(_ text: String, @ViewBuilder header: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack { header() }.frame(height: 26)
      ScrollView {
        Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

struct DestinationLanguagePicker: View {
  @Binding var code: String?

  var body: some View {
    Picker(LocalizableKey.language.string, selection: $code) {
      Text(LocalizableKey.sameAsOriginal.string).tag(nil as String?)
      ForEach(Language.all) { language in
        Text(language.localizedName).tag(Optional(language.code))
      }
      if let code, !Language.all.contains(where: { $0.code == code }) {
        Text(Language.named(code: code).localizedName).tag(Optional(code))
      }
    }
  }
}

struct CaptionFileActions: View {
  @Environment(StudioController.self) private var studio
  let files: [URL]

  var body: some View {
    ForEach(files, id: \.self) { url in
      let format = url.pathExtension.uppercased()
      HStack {
        Button("Reveal \(format) Captions", systemImage: "captions.bubble") {
          NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        Button("Save \(format) As…", systemImage: "square.and.arrow.down") {
          let panel = NSSavePanel()
          panel.nameFieldStringValue = url.lastPathComponent
          panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            do {
              try Data(contentsOf: url).write(to: destination, options: .atomic)
              studio.showOverlay("Saved \(destination.lastPathComponent)", symbol: "checkmark.circle")
            } catch {
              studio.showOverlay(error.localizedDescription, symbol: "exclamationmark.triangle", isError: true)
            }
          }
        }
        .labelStyle(.iconOnly)
        .help("Save \(format) As…")
      }
    }
  }
}

private struct StepMediaOutput: View {
  @Environment(StudioController.self) private var studio
  let assets: [MediaAsset]
  @State private var playingID: UUID?
  @State private var livePreview: MediaAsset?

  var body: some View {
    ForEach(assets) { asset in
      VStack(alignment: .leading, spacing: 6) {
        if asset.kind.isVideoCompatible {
          Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay {
            if playingID == asset.id {
              VideoPlayback(url: asset.localURL())
                .onDisappear {
                  if playingID == asset.id { playingID = nil }
                }
            } else {
              VideoThumbnail(asset: asset, style: .step) {
                if asset.isLiveMotion { livePreview = asset } else { playingID = asset.id }
              }
            }
          }
          .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
          ZStack {
            RoundedRectangle(cornerRadius: 8)
              .fill(Color.secondary.opacity(0.12))
              .frame(height: 110)
            if asset.kind == .image, let img = NSImage(contentsOf: asset.localURL()) {
              Image(nsImage: img)
                .resizable()
                .scaledToFill()
                .frame(height: 110)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
              VStack(spacing: 4) {
                Image(systemName: asset.kind.symbolName)
                  .font(.title3)
                  .foregroundStyle(Color.accentColor)
                Text(asset.title)
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              .padding(.horizontal, 8)
            }
          }
        }
        Text(asset.title)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        CaptionFileActions(files: asset.captionFiles())
      }
      .contentShape(RoundedRectangle(cornerRadius: 8))
      .contextMenu {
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
    }
    .sheet(item: $livePreview) { VideoPreviewSheet(title: $0.title, url: $0.localURL()) }
  }
}

private struct StepConfiguration: View {
  @Environment(StudioController.self) private var studio
  @Binding var step: WorkflowStepDefinition
  let siblings: [WorkflowStepDefinition]
  var connectEmail: (() -> Void)?

  private var emailAccounts: [PublishingAccount] {
    studio.accounts.filter { $0.platform.isEmail }
  }

  private var emailValidationMessage: String? {
    do {
      _ = try EmailDeliveryService.parseRecipients(step.emailTo)
      _ = try EmailDeliveryService.parseRecipients(step.emailCc)
      _ = try EmailDeliveryService.parseRecipients(step.emailBcc)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  var body: some View {
    if step.kind == .sendEmail {
      let missing = step.emailAccountID != nil && !emailAccounts.contains { $0.id == step.emailAccountID }
      Section {
        Picker("From", selection: $step.emailAccountID) {
          if emailAccounts.count == 1 {
            Text("Automatic (\(emailAccounts[0].accountLabel))").tag(nil as UUID?)
          } else {
            Text(emailAccounts.isEmpty ? "No email account" : "Choose account…").tag(nil as UUID?)
          }
          if missing {
            Text("Account unavailable").tag(step.emailAccountID).disabled(true)
          }
          ForEach(emailAccounts) { account in
            Text("\(account.accountLabel) · \(account.platform.displayName)").tag(Optional(account.id))
          }
        }
        .disabled(emailAccounts.isEmpty)
        .accessibilityLabel("Email account")

        if emailAccounts.isEmpty, let connectEmail {
          Button("Connect Gmail or Outlook…", action: connectEmail)
        }
      } header: {
        Text("Email Account")
      } footer: {
        if emailAccounts.isEmpty {
          Text("Connect a Gmail or Outlook account in Accounts to send email from this step.")
        } else {
          Text("Supports multiple connected Gmail and Outlook accounts.")
        }
      }

      Section {
        TextField("To", text: Binding(
          get: { step.emailTo ?? "" },
          set: { step.emailTo = $0.isEmpty ? nil : $0 }
        ), prompt: Text("recipient@example.com"))
        TextField("Cc", text: Binding(
          get: { step.emailCc ?? "" },
          set: { step.emailCc = $0.isEmpty ? nil : $0 }
        ), prompt: Text("Optional"))
        TextField("Bcc", text: Binding(
          get: { step.emailBcc ?? "" },
          set: { step.emailBcc = $0.isEmpty ? nil : $0 }
        ), prompt: Text("Optional"))
        TextField("Subject", text: Binding(
          get: { step.emailSubject ?? "" },
          set: { step.emailSubject = $0.isEmpty ? nil : $0 }
        ), prompt: Text("Defaults to draft title"))
        Toggle("Pause before sending", isOn: $step.requiresReview)
          .toggleStyle(.switch)
      } header: {
        Text("Message")
      } footer: {
        if let warning = emailValidationMessage {
          Label(warning, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
        } else {
          Text("Separate multiple recipients with commas. The previous step’s text is sent as the email body.")
        }
      }
    }

    if step.kind == .generateImage {
      Section {
        Toggle("Generate in Film Studio", isOn: Binding(get: { step.filmStudioImage == true }, set: {
          step.filmStudioImage = $0
          if $0 { step.modelRef = nil }
        }))
      } footer: {
        Text("Film Studio images can appear in a later agent composition. Generation uses Film Studio credits.")
      }
    }
    if let kind = step.kind.modelKind, step.filmStudioImage != true {
      Section {
        let textPurpose: Preferences.Purpose = step.kind == .translate ? .translate : .rewrite
        if step.kind == .generateNarrative {
          let auto = step.agentChoosesNarrative == true
          StepModelPicker(kind: .text, purpose: .rewrite, selected: auto ? nil : step.modelRef, inline: true,
                          label: "Script model", agentChooses: auto, onAuto: {
            if !auto { step.modelRef = nil }
            step.agentChoosesNarrative = true
          }) { ref in
            step.agentChoosesNarrative = nil
            step.modelRef = ref
          }
          if auto {
            StepModelPicker(kind: .text, purpose: .rewrite, selected: step.modelRef, inline: true,
                            label: "Choosing agent", defaultTitle: "Last rewrite model") { step.modelRef = $0 }
          }
        } else {
          StepModelPicker(kind: kind, purpose: kind == .image ? .image : textPurpose,
                          selected: step.modelRef, inline: true) { step.modelRef = $0 }
        }

        if step.kind.isTranslation {
          Picker("Target language", selection: Binding(
            get: { step.targetLanguageCode ?? "ja" },
            set: {
              var updated = step
              updated.targetLanguageCode = $0
              updated.title = updated.defaultLabel
              step = updated
            }
          )) {
            ForEach(Language.all) { language in
              Text(language.name).tag(language.code)
            }
          }
        } else if step.kind == .rewrite {
          let presets = studio.workspace.rewritePresets(for: step.branchPlatform, presetID: step.presetID, custom: step.customPlatform)
          RewritePresetPickers(presets: presets, shared: step.branchPlatform == nil,
                               selectPreset: { step.selectRewritePreset($0) },
                               toneRaw: $step.toneRaw)
          RewriteWordLimitField(limit: $step.wordLimit)

          if step.branchPlatform != nil {
            DestinationLanguagePicker(code: $step.targetLanguageCode)
          }
          let autoFormat = PlatformFormattingPolicy.preferredFormat(
            for: step.branchPlatform,
            presetID: presets.selected?.id,
            presetTemplate: presets.selected?.preset.template,
            instructions: step.instructions,
            override: .automatic
          )
          Picker("Formatting", selection: Binding(
            get: { step.outputFormat },
            set: { step.outputFormat = $0 }
          )) {
            Text("Automatic (\(autoFormat.displayName))").tag(RewriteOutputFormat.automatic)
            Text("Plain text").tag(RewriteOutputFormat.plainText)
            Text("Keep Markdown").tag(RewriteOutputFormat.markdown)
          }
        }
        if step.kind.usesSearch { FlowcySearchInfo() }
      } header: {
        Text(step.kind.isTranslation ? "Translation" : step.kind == .rewrite ? "Writing" : "Model")
      }
    }

    if step.kind == .exportCaptions {
      Section {
        Picker("Format", selection: $step.captionFormat) {
          ForEach(CaptionFormat.allCases, id: \.self) { format in
            Text(format.title).tag(format)
          }
        }
      } header: {
        Text("Soft captions")
      } footer: {
        Text("Saves separate files beside the video. Uses existing captions or narration timing when available. Otherwise, timing is estimated from the script. Open Result to save a copy.")
      }
    } else if step.kind == .translateVideo {
      Section {
        ForEach(VideoTranslationPart.allCases, id: \.self) { part in
          Toggle(part.title, isOn: Binding(
            get: { step.translatedParts.contains(part) },
            set: { selected in
              var parts = step.translatedParts
              if selected { parts.insert(part) } else { parts.remove(part) }
              if !parts.isEmpty { step.translationParts = parts }
            }
          ))
          .toggleStyle(.checkbox)
          .disabled(step.translatedParts == [part])
        }
      } header: {
        HStack {
          Text("Translate")
          Spacer()
          Button("Select All") { step.translationParts = nil }
            .buttonStyle(.link)
            .disabled(step.translatedParts.count == VideoTranslationPart.allCases.count)
        }
      } footer: {
        Text(step.translatedParts.contains(.narration)
             ? "Re-recording existing narration uses Film Studio credits. Music stays unchanged."
             : "Keeps the original voice and music.")
      }
    } else if step.kind == .generateVideo {
      VideoStepConfiguration(step: $step, siblings: siblings)
        .id(step.id)
    } else if step.kind.isAudioStep {
      Section {
        if step.kind == .generateAudio {
          Picker("Track", selection: Binding(get: { step.isMusic }, set: { step.audioIsMusic = $0 })) {
            Text("Narration").tag(false)
            Text("Music").tag(true)
          }
        }
        if step.isMusic {
          FilmModelPicker(capability: .music, selection: $step.musicModelID)
        } else {
          SpeechProviderPicker(selection: $step.speechProvider)
        }
        Toggle("Use an agent for direction", isOn: Binding(get: { step.usesAudioAgent }, set: {
          step.directAudioWithAgent = $0
          if !$0 && !step.choosesAudioModel { step.modelRef = nil }
        }))
        .onChange(of: step.choosesAudioModel) { _, choosing in
          if !choosing && !step.usesAudioAgent { step.modelRef = nil }
        }
        if step.usesAudioAgent || step.choosesAudioModel {
          StepModelPicker(kind: .text, purpose: .rewrite, selected: step.modelRef, inline: true,
                          label: step.usesAudioAgent ? "Directing agent" : "Choosing agent",
                          defaultTitle: "Last rewrite model") { ref in
            // A chooser alone should never turn on prompt writing for legacy steps.
            step.directAudioWithAgent = step.usesAudioAgent
            step.modelRef = ref
          }
        }
        if step.isMusic {
          Stepper(value: Binding(get: { step.durationSeconds ?? 15 }, set: { step.durationSeconds = $0 }),
                  in: 5...60, step: 5) {
            LabeledContent("Target length", value: "\(step.durationSeconds ?? 15)s")
          }
        }
      } header: {
        Text("Film Studio")
      } footer: {
        if step.choosesAudioModel {
          Text(step.usesAudioAgent ? "The directing agent also chooses the generator." : "The agent chooses the generator and keeps your instructions unchanged.")
        }
        Text(step.isMusic
          ? "Film Studio generates a 30 or 60 second track."
          : "Film Studio speaks the script as written. Long scripts are recorded in parts and joined.")
      }
    }

    if step.kind == .compose || (step.kind == .generateVideo && !step.usesVideoModel) {
      Section {
        FilmRenderControls(settings: Binding(get: { step.renderSettings ?? FilmRenderSettings() },
                                           set: { step.renderSettings = $0 }), inherit: step.kind == .compose, showCaptions: step.kind == .compose)
      } header: {
        Text("Video export")
      } footer: {
        Text("The resolution sets the shorter edge.")
      }
    }

    if step.kind == .updateDraft {
      DraftUpdateConfiguration(step: $step)
    } else if step.kind == .loop {
      LoopConfiguration(step: $step, siblings: siblings)
    }

    if ![.originalText, .splitByPlatform, .sendEmail, .updateDraft, .loop, .exportCaptions, .composePost].contains(step.kind) {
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
        if step.usesVideoModel {
          Text("Describe the subject, action and camera movement. Film Studio receives these directions with the draft text.")
        } else if step.kind == .translateVideo {
          Text("Add terminology or style preferences for the selected parts.")
        } else if step.usesMotionAgent {
          Text("Describe scenes, movement, transitions and the pace of your story.")
        } else if step.kind == .generateVideo {
          Text(step.videoMode == .remotion
               ? "Use slow or fast for motion and a hex color for accents."
               : "Try “slow blue sphere #4080FF” or “fast cube #FF8040”.")
        } else if step.kind == .sourcePageCheck || step.kind == .referenceCheck {
          Text("Add public HTTPS links in Instructions or the draft. Up to five pages are checked.")
        }
      }
    }
  }
}

struct FilmRenderControls: View {
  @Binding var settings: FilmRenderSettings
  var inherit = false
  var showCaptions = true

  var body: some View {
    Picker("Resolution", selection: $settings.shortEdge) {
      Text("Source").tag(nil as Int?)
      ForEach(FilmRenderSettings.resolutions, id: \.self) { Text(verbatim: "\($0)p").tag(Optional($0)) }
    }
    Picker("Frame rate", selection: $settings.fps) {
      Text(inherit ? "Source" : "Default (30 fps)").tag(nil as Int?)
      ForEach(FilmRenderSettings.frameRates, id: \.self) { Text("\($0) fps").tag(Optional($0)) }
    }
    if inherit {
      Picker("Export captions", selection: $settings.exportCaptions) {
        Text("Use video setting").tag(nil as Bool?)
        Text("WebVTT and SRT").tag(Optional(true))
        Text("Off").tag(Optional(false))
      }
    } else if showCaptions {
      Toggle("Export captions (.srt)", isOn: Binding(get: { settings.exportCaptions == true },
                                                    set: { settings.exportCaptions = $0 }))
    }
  }
}

private struct VideoStepConfiguration: View {
  @Binding var step: WorkflowStepDefinition
  let siblings: [WorkflowStepDefinition]

  private var hasNarrationStep: Bool { siblings.contains { $0.kind.isAudioStep && !$0.isMusic } }
  private var hasMusicStep: Bool { siblings.contains { $0.isMusic } }

  private func option(_ path: WritableKeyPath<WorkflowStepDefinition, Bool?>) -> Binding<Bool> {
    Binding(get: { step[keyPath: path] == true }, set: { step[keyPath: path] = $0 })
  }

  private func choose(_ id: String?) {
    var updated = step
    if updated.usesVideoModel != (id != nil) { updated.videoLength = .short }
    updated.videoModelID = id
    updated.agentMotion = nil
    updated.generationLocation = updated.effectiveLocation
    updated.modelRef = nil
    if !updated.supportsVideoDuration { updated.durationSeconds = 8 }
    if !updated.videoAspects.contains(updated.videoAspect) { updated.aspectRatio = nil }
    step = updated
  }

  var body: some View {
    Section {
      Picker("Video mode", selection: Binding(get: { step.usesVideoModel }, set: { useModel in
        guard useModel != step.usesVideoModel else { return }
        choose(useModel ? WorkflowStepDefinition.automaticModel : nil)
        if useModel { step.renderSettings = FilmRenderSettings(exportCaptions: step.renderSettings?.exportCaptions) }
      })) {
        Text("Video model").tag(true)
        Text("Remotion video").tag(false)
      }
      Toggle("Soft captions (.vtt and .srt)", isOn: $step.exportsVideoCaptions)
      if step.usesVideoModel {
        FilmModelPicker(capability: .video, selection: Binding(get: { step.videoModelID }, set: choose))
        if step.videoModelID == WorkflowStepDefinition.agentVideoModel {
          StepModelPicker(kind: .text, purpose: .rewrite, selected: step.modelRef, inline: true,
                          label: "Choosing agent", defaultTitle: "Last rewrite model") { step.modelRef = $0 }
        }
      } else {
        Picker("Composition", selection: Binding(get: { step.usesMotionAgent }, set: { agent in
          step.agentMotion = agent
          step.modelRef = nil
          if agent {
            step.motionNarration = step.motionNarration ?? !hasNarrationStep
            step.motionMusic = step.motionMusic ?? !hasMusicStep
          }
        })) {
          Text("Template").tag(false)
          Text("Agent design").tag(true)
        }
        if step.usesMotionAgent {
          StepModelPicker(kind: .text, purpose: .rewrite, selected: step.modelRef, inline: true,
                          label: "Design agent") { step.modelRef = $0 }
        } else {
          Picker("Style", selection: Binding(get: { step.videoMode }, set: { step.filmStudioMode = $0 })) {
            ForEach(FilmStudioMode.allCases, id: \.self) { Text($0.title).tag($0) }
          }
        }
      }
      Picker("Aspect ratio", selection: Binding(get: { step.videoAspect }, set: { step.aspectRatio = $0 })) {
        ForEach(step.videoAspects, id: \.self) { Text($0) }
      }
      if step.usesVideoModel {
        Picker("Duration", selection: Binding(get: { step.videoSeconds }, set: { step.durationSeconds = $0 })) {
          ForEach(step.modelVideoDurations, id: \.self) { Text("\($0)s").tag($0) }
        }
      } else {
        Picker("Length", selection: $step.videoLength) {
          ForEach(VideoLength.allCases) { length in
            if let detail = length.detail {
              Text("\(length.title) · \(detail)").tag(length)
            } else {
              Text(length.title).tag(length)
            }
          }
        }
        if step.videoLength == .custom {
          CustomVideoLengthField(seconds: Binding(
            get: { step.videoSeconds },
            set: { value in
              var updated = step
              updated.videoLength = .custom
              updated.durationSeconds = value
              step = updated
            }
          ))
        } else if step.videoLength == .auto && !step.usesMotionAgent {
          StepModelPicker(kind: .text, purpose: .rewrite, selected: step.modelRef, inline: true,
                          label: "Timing agent", defaultTitle: "Last rewrite model") { step.modelRef = $0 }
        }
      }
    } header: {
      Text("Film Studio")
    } footer: {
      if step.exportsVideoCaptions {
        Text("Caption files are saved alongside the video. Timing follows the narration or is estimated from the script.")
      }
      if step.usesVideoModel {
        Text(step.videoModelID == WorkflowStepDefinition.agentVideoModel
          ? "The agent chooses a compatible model for each run. Cloud generation uses Film Studio credits."
          : "Cloud generation uses Film Studio credits.")
      } else if step.usesMotionAgent {
        Text("The agent designs original motion for your text. Length is a rough target and grows to fit the narration.")
      } else {
        Text("Film Studio creates a project for the flow and renders an editable composition on this Mac.")
      }
    }
    if step.usesMotionAgent { soundAndDepth }
  }

  private var soundAndDepth: some View {
    Section {
      Toggle("Narration", isOn: option(\.motionNarration))
      if step.includesNarration { SpeechProviderPicker(selection: $step.speechProvider) }
      Toggle("Music", isOn: option(\.motionMusic))
      if step.includesMusic { FilmModelPicker(capability: .music, selection: $step.musicModelID) }
      Toggle("3D models", isOn: option(\.motion3D))
    } header: {
      Text("Include")
    } footer: {
      if (step.includesNarration && hasNarrationStep) || (step.includesMusic && hasMusicStep) {
        Label("This branch also has a separate audio step. Turn off one of them to avoid paying for both.",
              systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
      } else {
        Text("Narration and music use Film Studio credits. Each chapter gets its own music, so longer videos use more. The agent builds 3D models from shapes, lights and materials.")
      }
    }
    .toggleStyle(.switch)
  }
}

private struct CustomVideoLengthField: View {
  @Binding var seconds: Int
  @State private var draft: String?
  @FocusState private var focused: Bool

  var body: some View {
    LabeledContent("Custom length") {
      HStack(spacing: 6) {
        TextField("Custom length", text: Binding(
          get: { draft ?? VideoLength.formatted(seconds) },
          set: { text in
            draft = text
            if let value = VideoLength.parse(text) { seconds = value }
          }
        ))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .frame(width: 100)
        .focused($focused)
        .onSubmit { focused = false }
        .onChange(of: focused) { _, editing in
          if !editing { draft = nil }
        }
        .help("Enter seconds, minutes:seconds, or hours:minutes:seconds.")
        Stepper("Adjust length", value: $seconds, in: VideoLength.validSeconds)
          .labelsHidden()
          .onChange(of: seconds) { _, value in
            if draft.flatMap(VideoLength.parse) != value { draft = nil }
          }
      }
    }
    if let draft, VideoLength.parse(draft) == nil {
      Text("Enter a positive duration, such as 90, 12:30, or 1:02:03.")
        .font(.caption)
        .foregroundStyle(.red)
    }
  }
}

struct SpeechProviderPicker: View {
  @Binding var selection: String?

  var body: some View {
    Picker("Speech provider", selection: $selection) {
      Text("Film Studio default").tag(nil as String?)
      Text("Auto · Agent decides").tag(WorkflowStepDefinition.automaticModel)
      ForEach(SpeechProvider.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
    }
  }
}

struct FilmModelPicker: View {
  @Environment(StudioController.self) private var studio
  let capability: FilmModelCapability
  @Binding var selection: String?
  @State private var models: [FilmGenerationModel] = []
  @State private var loadError: String?
  @State private var loading = false

  var body: some View {
    let installed = FilmStudioInstallation.shared.installed
    let auto = WorkflowStepDefinition.automaticModel
    let missing = selection != nil && selection != auto && !models.contains { $0.id == selection }
    HStack {
      Picker(capability == .video ? "Video model" : "Music model", selection: $selection) {
        if capability == .music { Text("Film Studio default").tag(nil as String?) }
        Text("Auto · Agent decides").tag(auto)
        if missing, let selection { Text(selection).tag(selection).disabled(true) }
        ForEach(models) { model in
          Text(model.displayName).tag(model.id)
        }
      }
      Button("Refresh models", systemImage: "arrow.clockwise") {
        Task { await loadModels(refresh: true) }
      }
      .labelStyle(.iconOnly)
      .disabled(loading || !installed)
      .opacity(loading ? 0 : 1)
      .overlay { if loading { ProgressView().controlSize(.small) } }
    }
    .task(id: installed) {
      if installed { await loadModels(refresh: false) }
      else { models = []; loadError = nil }
    }
    if installed, let warning = loadError ?? (missing && !loading ? "Model unavailable. Choose another model." : nil) {
      Label(warning, systemImage: "exclamationmark.triangle")
        .font(.caption).foregroundStyle(.orange)
    }
  }

  private func loadModels(refresh: Bool) async {
    loading = true
    loadError = nil
    defer { loading = false }
    do {
      models = try await studio.filmStudio.models(for: capability, refresh: refresh)
    } catch {
      if !Task.isCancelled { loadError = error.localizedDescription }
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
  var label: String?
  var defaultTitle = "Automatic"
  /// Off where the picker sets the default itself, or needs a model.
  var showsStepDefault = true
  var agentChooses = false
  var onAuto: (() -> Void)?
  let onPick: (ModelRef?) -> Void

  private var modelLabel: String { label ?? LocalizableKey.model.string }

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
    let standard = showsStepDefault && kind == .text ? preferences.defaultAgent(.flowStep) : nil
    let fallback = standard.map { "Default · \(providers.displayName($0))" } ?? (onAuto == nil ? defaultTitle : "Last rewrite model")
    let automatic = "Auto · Agent decides"
    return LazyPullDownMenu(title: agentChooses ? automatic : selected.map(providers.displayName) ?? fallback) {
      let menu = ModelMenuEntries(providers: providers, preferences: preferences, openSettings: openSettings)
      var entries: [MenuEntry] = []
      if let onAuto { entries.append(.action(automatic, checked: agentChooses) { onAuto() }) }
      entries.append(.action(fallback, checked: selected == nil && !agentChooses) { onPick(nil) })
      entries.append(.separator)
      return entries + menu.entries(kind: kind, purpose: purpose, selected: selected) { onPick($0) }
    }
    .accessibilityLabel(modelLabel)
    .help(selected?.modelID ?? "Use the default model for this step")
  }
}

extension SplitMovePreview: Identifiable {
  var id: UUID { step.id }
}

// MARK: - Dedicated Full-Height Sheets for Flow CUD Actions

private struct DuplicateFlowSheet: View {
  @Environment(\.dismiss) private var dismiss
  let source: Workflow
  let includesEdits: Bool
  @State var name: String
  let onDuplicate: (String) -> Void

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          LabeledContent("Original", value: "\(source.name) v\(source.currentVersionNumber)")
          TextField("Flow Name", text: $name)
        } footer: {
          Text(includesEdits
            ? "The copy will include your unsaved edits. The original will stay unchanged."
            : "The copy starts at version 1 with the same steps and settings.")
        }
      }
      .formStyle(.grouped)
      .frame(maxHeight: .infinity)
      Divider()
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Duplicate") {
          onDuplicate(name.trimmed)
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(name.trimmed.isEmpty)
      }
      .padding()
    }
    .frame(width: 440, height: 240)
    .navigationTitle("Duplicate Flow")
  }
}

private struct EditStepSheet: View {
  @Environment(\.dismiss) private var dismiss
  let original: WorkflowStepDefinition
  let location: String
  let siblings: [WorkflowStepDefinition]
  let previous: WorkflowStepDefinition?
  let onSave: (WorkflowStepDefinition) -> Void
  @State private var step: WorkflowStepDefinition
  @State private var alias: String

  init(step: WorkflowStepDefinition, location: String, siblings: [WorkflowStepDefinition],
       connections: WorkflowGraphBuilder.Connections, onSave: @escaping (WorkflowStepDefinition) -> Void) {
    original = step
    self.location = location
    self.siblings = siblings
    previous = connections.canChooseInput && step.kind != .translateVideo && step.kind != .exportCaptions ? connections.previous : nil
    self.onSave = onSave
    _step = State(initialValue: step)
    _alias = State(initialValue: step.stepAlias ?? "")
  }

  private var editedStep: WorkflowStepDefinition {
    var updated = step
    updated.setStepAlias(alias)
    return updated
  }

  private var height: CGFloat {
    switch step.kind {
    case .originalText, .splitByPlatform: previous == nil ? 230 : 345
    case .exportCaptions: 350
    case .updateDraft: 440
    default: 620
    }
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          LabeledContent("Step", value: step.defaultLabel)
          TextField("Alias", text: $alias, prompt: Text(step.defaultLabel))
        } footer: {
          Text("Leave blank to use the default step name.")
        }
        if let previous {
          Section {
            StepInputPicker(previous: previous, branch: step.branchPlatform, depends: Binding(
              get: { step.usesPreviousOutput },
              set: { step.dependsOnPrevious = $0 }
            ))
          }
        }
        StepConfiguration(step: $step, siblings: siblings)
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("Edit Step")
      .navigationSubtitle(location)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            onSave(editedStep)
            dismiss()
          }
          .keyboardShortcut(.defaultAction)
          .disabled(editedStep == original || (step.wordLimit ?? 1) < 1)
        }
      }
    }
    .frame(width: 520, height: height)
  }
}

private struct AliasSheet: View {
  @Environment(\.dismiss) private var dismiss
  let title: String
  let label: String
  let defaultName: String
  let alias: String?
  let hint: String
  let onSave: (String) -> Void
  @State private var name: String

  init(title: String, label: String, defaultName: String, alias: String?, hint: String,
       onSave: @escaping (String) -> Void) {
    self.title = title
    self.label = label
    self.defaultName = defaultName
    self.alias = alias
    self.hint = hint
    self.onSave = onSave
    _name = State(initialValue: alias ?? "")
  }

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          LabeledContent(label, value: defaultName)
          TextField("Alias", text: $name, prompt: Text(defaultName))
        } footer: {
          Text(hint)
        }
      }
      .formStyle(.grouped)
      .frame(maxHeight: .infinity)
      Divider()
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") {
          onSave(name.trimmed)
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(name.trimmed == (alias ?? ""))
      }
      .padding()
    }
    .frame(width: 400, height: 230)
    .navigationTitle(title)
  }
}

struct RewriteDestinationSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(StudioController.self) private var studio
  @State var step: WorkflowStepDefinition
  @State var name: String
  let steps: [WorkflowStepDefinition]
  let addingRewrite: Bool
  var composerNames: [String]?
  let onSave: (WorkflowStepDefinition, String) -> Void

  private var editing: Bool { steps.contains { $0.id == step.id } }
  private var platform: PublishingPlatform { step.branchPlatform ?? .x }
  private var action: String {
    if composerNames != nil { return "Add Variant" }
    if editing { return "Save" }
    return addingRewrite ? "Add Rewrite" : "Add Platform"
  }
  private var validation: String? {
    if platform == .custom && step.customPlatform == nil { return "Choose a custom platform." }
    if addingRewrite && name.trimmed.isEmpty && platform != .custom { return "Enter a name for this post." }
    let proposed = name.trimmed.isEmpty ? step.customChoice?.name ?? platform.displayName : name.trimmed
    if composerNames?.contains(where: { $0.localizedCaseInsensitiveCompare(proposed) == .orderedSame }) == true {
      return "Enter a different alias for this variant."
    }
    let siblings = WorkflowGraphBuilder.destinations(for: platform, in: steps).filter { post in
      post.rewrite != nil && !post.steps.contains { $0.id == step.id }
    }
    if siblings.contains(where: { ($0.alias ?? platform.displayName).lowercased() == proposed.lowercased() }) {
      return "Choose a unique alias for this \(platform.displayName) rewrite."
    }
    if let raw = step.publishURL?.trimmed, !raw.isEmpty, BrowserSharePlan.browserURL(raw) == nil {
      return "Enter a complete HTTPS URL without credentials."
    }
    return nil
  }

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          DestinationPlatformPicker(platform: platform, custom: step.customPlatform,
                                    platforms: editing || addingRewrite ? [platform] : PublishingPlatform.socialPlatforms + [.custom]) { selected, custom in
            if platform != selected || step.customPlatform?.id != custom?.id { step.publishURL = nil }
            step.branchPlatform = selected
            step.customPlatform = custom
            step.presetID = custom?.presetID ?? selected.defaultPresetID
            step.toneRaw = nil
          }
          TextField("Alias", text: $name, prompt: Text(step.customChoice?.name ?? "Long Post or Short Post"))
          let presets = studio.workspace.rewritePresets(for: platform, presetID: step.presetID, custom: step.customPlatform)
          RewritePresetPickers(presets: presets, shared: false, selectPreset: { step.selectRewritePreset($0) },
                               toneRaw: $step.toneRaw)
          RewriteWordLimitField(limit: $step.wordLimit)
          if composerNames == nil { DestinationLanguagePicker(code: $step.targetLanguageCode) }
          if let limit = step.customChoice?.characterLimit { LabeledContent("Character limit", value: "\(limit)") }
        } footer: {
          if composerNames != nil {
            Text("Start with a copy of the caption and media. Use Run in Composer to rewrite the copy with these settings.")
          } else {
            Text("The alias names the post in Composer. Rewrite tries up to \(RewriteWordLimit.maxAttempts) times to meet the limits. A later translation can change the language and length.")
          }
        }
        Section {
          TextField("Publish URL", text: Binding(get: { step.publishURL ?? "" }, set: { step.publishURL = $0 }),
                    prompt: Text(platform == .custom ? "Copy and export only" : "Platform default"))
        } footer: {
          Text("Optional. A custom HTTPS page opens in your browser with the caption copied for pasting.")
        }
        if let validation { Label(validation, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
      }
      .formStyle(.grouped)
      .frame(maxHeight: .infinity)
      Divider()
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(action) {
          step.publishURL = step.publishURL?.trimmed
          if step.publishURL == "" { step.publishURL = nil }
          if !editing && step.presetID == nil { step.presetID = platform.defaultPresetID }
          onSave(step, name.trimmed)
          dismiss()
        }
        .disabled(validation != nil || (step.wordLimit ?? 1) < 1)
        .keyboardShortcut(.defaultAction)
      }
      .padding()
    }
    .frame(width: 480, height: 560)
    .navigationTitle(editing ? "Edit Destination" : action)
  }
}

/// Text that belongs to an existing post instead of starting another one.
enum PostPart: CaseIterable, Identifiable {
  case title, alternate
  var id: Self { self }

  var title: String { self == .title ? "Write Title" : "Alternate Text" }
  var subtitle: String {
    self == .title ? "Writes a title for this post." : "Rewrites the text as another option for this post. Choose which one to use."
  }
  var symbolName: String { self == .title ? "textformat" : "text.badge.plus" }
}

struct AddStepSheet: View {
  @Environment(\.dismiss) private var dismiss
  let targetBranch: PublishingPlatform?
  let cardTitle: String?
  let previous: WorkflowStepDefinition?
  let allowsSplit: Bool
  var allowsComposePost = false
  let postParts: [PostPart]
  let onSelect: (StepKind, PostPart?, Bool) -> Void
  @State private var depends = true
  @State private var searchText = ""

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Add Step")
            .font(.headline)
          Text(targetBranch.map { "Adding to \(cardTitle ?? $0.displayName)" } ?? "Adding to Shared workflow")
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

      if let previous, previous.kind != .originalText {
        StepInputPicker(previous: previous, branch: targetBranch, depends: $depends)
          .padding(.horizontal, 18)
          .padding(.vertical, 12)
        Divider()
      }

      List {
        let parts = postParts.filter { searchText.trimmed.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText)
          || $0.subtitle.localizedCaseInsensitiveContains(searchText) }
        if !parts.isEmpty {
          Section("THIS POST") {
            ForEach(parts) { part in
              choice(part.title, subtitle: part.subtitle, symbol: part.symbolName) { onSelect(.rewrite, part, depends) }
            }
          }
        }
        ForEach(StepCategory.allCases) { category in
          let kinds = StepKind.addableKinds.filter { kind in
            kind.category == category
              && (kind != .exportCaptions || (previous?.kind.outputType == .video && depends))
              && (kind != .translateVideo || (previous?.isEditableVideo == true && depends))
              && (targetBranch == nil && allowsSplit || kind != .splitByPlatform)
              && (allowsComposePost || kind != .composePost)
              && (kind != .loop || (previous?.kind.canRepeat == true && depends))
              && (searchText.trimmed.isEmpty || kind.title.localizedCaseInsensitiveContains(searchText) || kind.subtitle.localizedCaseInsensitiveContains(searchText))
          }
          if !kinds.isEmpty {
            Section(category.displayName) {
              ForEach(kinds) { kind in
                choice(kind.title, subtitle: kind.subtitle, symbol: kind.symbolName) { onSelect(kind, nil, depends) }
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

  private func choice(_ title: String, subtitle: String, symbol: String, select: @escaping () -> Void) -> some View {
    Button {
      select()
      dismiss()
    } label: {
      HStack(spacing: 12) {
        Image(systemName: symbol)
          .foregroundStyle(Color.accentColor)
          .frame(width: 22)
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.callout.weight(.medium))
          Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.vertical, 3)
  }
}

struct CreateFlowSheet: View {
  @Environment(Preferences.self) private var preferences
  @State private var selectedChoices: Set<String> = []

  private var customChoices: [(CustomPlatform, String)] {
    preferences.customPlatforms.flatMap { platform in
      platform.choices.filter { selectedChoices.contains($0.presetID) }.map { (platform, $0.presetID) }
    }
  }
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var summary = ""
  @State private var selectedPlatforms: Set<PublishingPlatform> = [.x, .linkedin]
  @State private var includeTranslation = false
  @State private var translateBeforeSplit = true
  @State private var languageCode = "ja"
  let onCreate: (String, String, [PublishingPlatform], [(CustomPlatform, String)], Bool, String?) -> Void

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
          ForEach(PublishingPlatform.socialPlatforms) { platform in
            Toggle(platform.displayName, isOn: Binding(
              get: { selectedPlatforms.contains(platform) },
              set: { checked in
                if checked { selectedPlatforms.insert(platform) } else { selectedPlatforms.remove(platform) }
              }
            ))
          }
        }
        Section(LocalizableKey.customPlatforms.string) {
          ForEach(preferences.customPlatforms.flatMap(\.choices)) { choice in
            Toggle(isOn: Binding(
              get: { selectedChoices.contains(choice.presetID) },
              set: { if $0 { selectedChoices.insert(choice.presetID) } else { selectedChoices.remove(choice.presetID) } }
            )) {
              Label(choice.name, systemImage: choice.icon)
            }
          }
          ManagePlatformsButton()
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
            PublishingPlatform.socialPlatforms.filter { selectedPlatforms.contains($0) },
            customChoices,
            translateBeforeSplit,
            includeTranslation ? languageCode : nil
          )
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .disabled(name.trimmed.isEmpty || (selectedPlatforms.isEmpty && customChoices.isEmpty))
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
                      post.unresolvedClaimCount = run.warningCount(for: post, references: references)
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
