import SwiftUI

/// Saved Flows library + Visual Flow Editor with shared/branched steps, move-across-split confirmation,
/// Fact Check review panel, and Film Studio cloud/local step recovery.
struct FlowsView: View {
  @Environment(StudioController.self) private var studio
  @State private var mode: FlowViewMode = .editor
  @State private var draftSteps: [WorkflowStepDefinition] = []
  @State private var hasUnsavedChanges = false

  // Dedicated CUD sheets
  @State private var showCreateFlowSheet = false
  @State private var showAddStepSheet = false
  @State private var addStepTargetBranch: PublishingPlatform? = nil
  @State private var showVersionsSheet = false
  @State private var pendingSplitMove: SplitMovePreview?
  @State private var pendingConsolidation: ConsolidationCheck?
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

      if mode == .library {
        savedFlowsLibrary
      } else {
        flowEditorWorkspace
      }
    }
    .onAppear { loadStepsFromSelectedWorkflow() }
    .onChange(of: studio.selectedWorkflowID) { loadStepsFromSelectedWorkflow() }
    .sheet(isPresented: $showCreateFlowSheet) {
      CreateFlowSheet { name, summary, platforms, translateFirst, lang in
        _ = studio.createWorkflow(name: name, summary: summary, platforms: platforms, translateBeforeSplit: translateFirst, languageCode: lang)
        loadStepsFromSelectedWorkflow()
        mode = .editor
      }
    }
    .sheet(isPresented: $showAddStepSheet) {
      AddStepSheet(targetBranch: addStepTargetBranch) { kind in
        appendStep(kind: kind, to: addStepTargetBranch)
      }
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
      titleVisibility: .visible
    ) {
      Button("Delete Flow", role: .destructive) {
        if let wf = pendingDeleteWorkflow { studio.deleteWorkflow(wf) }
        pendingDeleteWorkflow = nil
      }
    } message: {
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
        Text("\(wf.name) v\(wf.currentVersionNumber)")
          .font(.headline)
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

      if mode == .library {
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

        Button("Save Flow") {
          guard let wf else { return }
          let edges = WorkflowGraphBuilder.deriveEdges(from: draftSteps)
          do {
            _ = try WorkflowGraphValidator.topologicalOrder(steps: draftSteps, edges: edges)
            validationWarning = nil
            _ = studio.saveNewVersion(of: wf, steps: draftSteps, changeNote: "Edited workflow steps")
            hasUnsavedChanges = false
          } catch {
            validationWarning = error.localizedDescription
          }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!hasUnsavedChanges || wf == nil)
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
            .tag(Optional(wf.id))
          }
        }
      }
      .listStyle(.inset)
      .frame(minWidth: 280, idealWidth: 320, maxWidth: 380)

      if let wf = studio.selectedWorkflow, let version = wf.currentVersion {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            HStack {
              VStack(alignment: .leading, spacing: 4) {
                Text(wf.name)
                  .font(.title2.weight(.semibold))
                Text("Version \(wf.currentVersionNumber) · Used in \(wf.usageCount) drafts")
                  .font(.callout)
                  .foregroundStyle(.secondary)
              }
              Spacer()
              HStack(spacing: 8) {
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

                Button("Duplicate") {
                  _ = studio.duplicateWorkflow(wf)
                }
                .buttonStyle(.bordered)

                Button("Versions") {
                  showVersionsSheet = true
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                  pendingDeleteWorkflow = wf
                } label: {
                  Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
              }
            }

            if !wf.summary.isEmpty {
              Text(wf.summary)
                .font(.body)
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
              Text("STEPS")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              ForEach(Array(version.sharedSteps.enumerated()), id: \.element.id) { index, step in
                HStack(spacing: 8) {
                  Text("\(index + 1).")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                  Image(systemName: step.kind.symbolName)
                    .foregroundStyle(Color.accentColor)
                  Text(step.displayLabel)
                    .font(.callout.weight(.medium))
                  if step.isShared {
                    Text("SHARED")
                      .font(.caption2.weight(.semibold))
                      .foregroundStyle(.secondary)
                      .padding(.horizontal, 5)
                      .padding(.vertical, 2)
                      .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                  }
                }
              }

              ForEach(version.targetPlatforms) { platform in
                VStack(alignment: .leading, spacing: 6) {
                  Label(platform.displayName, systemImage: platform.symbolName)
                    .font(.subheadline.weight(.semibold))
                  ForEach(version.branchSteps(for: platform)) { step in
                    HStack(spacing: 8) {
                      Text("├")
                        .foregroundStyle(.tertiary)
                      Image(systemName: step.kind.symbolName)
                        .font(.caption)
                      Text(step.displayLabel)
                        .font(.callout)
                    }
                    .padding(.leading, 12)
                  }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
              }
            }
          }
          .padding(24)
        }
      } else {
        ContentUnavailableView("Select a Flow", systemImage: "arrow.triangle.branch")
      }
    }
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

        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            HStack {
              Text("WORKFLOW")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              Spacer()
              Button {
                addStepTargetBranch = nil
                showAddStepSheet = true
              } label: {
                Label("Add Step", systemImage: "plus")
              }
              .buttonStyle(.bordered)
              .controlSize(.small)

              Button("Consolidate Translate Above Split") {
                pendingConsolidation = WorkflowGraphValidator.checkConsolidationAboveSplit(kind: .translate, in: draftSteps)
              }
              .buttonStyle(.borderless)
              .font(.caption)
            }

            // Shared vertical chain above Split by Platform
            let shared = draftSteps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
            VStack(alignment: .leading, spacing: 0) {
              ForEach(Array(shared.enumerated()), id: \.element.id) { idx, step in
                stepNodeRow(step: step, canMoveUp: idx > 1, canMoveDown: idx < shared.count - 1 && step.kind != .originalText)
                if idx < shared.count - 1 {
                  Rectangle()
                    .fill(.separator)
                    .frame(width: 2, height: 14)
                    .padding(.leading, 22)
                }
              }
            }

            // Horizontal platform branches below Split
            let platforms = resolvedBranchPlatforms
            if !platforms.isEmpty {
              VStack(alignment: .leading, spacing: 10) {
                Text("PLATFORM BRANCHES")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: true) {
                  HStack(alignment: .top, spacing: 14) {
                    ForEach(platforms) { platform in
                      branchColumn(for: platform)
                    }
                  }
                  .padding(.vertical, 2)
                }
              }
            }
          }
          .padding(20)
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
            Task { await studio.runFlowForActiveDraft() }
          } label: {
            Label("Run Flow", systemImage: "play.fill")
          }
          .buttonStyle(.bordered)

          Button("Review Ready Posts") {
            studio.selectedDestination = .composer
          }
          .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
      }
      .frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)

      // Right Step Inspector
      stepInspectorPane
        .frame(minWidth: 280, idealWidth: 320, maxWidth: 380, maxHeight: .infinity)
    }
  }

  private func branchColumn(for platform: PublishingPlatform) -> some View {
    let steps = draftSteps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
    let timing = WorkflowGraphValidator.translationTiming(for: platform, in: draftSteps)
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label(platform.displayName, systemImage: platform.symbolName)
          .font(.subheadline.weight(.semibold))
        Spacer()
        if timing != .none {
          Text(timing == .translateFirst ? "Shared Trans." : "Local Trans.")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
        }
      }

      VStack(alignment: .leading, spacing: 6) {
        ForEach(Array(steps.enumerated()), id: \.element.id) { idx, step in
          stepNodeRow(step: step, canMoveUp: idx > 0, canMoveDown: idx < steps.count - 1)
        }
      }

      Button {
        addStepTargetBranch = platform
        showAddStepSheet = true
      } label: {
        Label("Add Step", systemImage: "plus")
          .font(.caption)
      }
      .buttonStyle(.borderless)
      .padding(.top, 2)
    }
    .padding(12)
    .frame(width: 210, alignment: .topLeading)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))
  }

  private func stepNodeRow(step: WorkflowStepDefinition, canMoveUp: Bool, canMoveDown: Bool) -> some View {
    let isSelected = studio.selectedStepID == step.id
    let result = studio.activeRun?.result(for: step.id)
    let state = result?.state ?? .waiting

    return HStack(spacing: 8) {
      Image(systemName: "line.3.horizontal")
        .font(.caption2)
        .foregroundStyle(.tertiary)

      Image(systemName: result == nil ? step.kind.symbolName : state.symbolName)
        .foregroundStyle(result == nil ? Color.accentColor : color(for: state))
        .frame(width: 16)

      VStack(alignment: .leading, spacing: 2) {
        Text(step.displayLabel)
          .font(.callout.weight(.medium))
          .lineLimit(1)
        if let result, result.state != .waiting {
          Text(result.progressLabel ?? result.state.displayName)
            .font(.caption2)
            .foregroundStyle(color(for: result.state))
        }
      }

      Spacer(minLength: 4)

      if step.isShared {
        Text("SHARED")
          .font(.caption2.weight(.semibold))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 5)
          .padding(.vertical, 2)
          .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
      }

      if step.kind != .originalText {
        Menu {
          if canMoveUp {
            Button("Move Up", systemImage: "arrow.up") { moveStep(step, delta: -1) }
          }
          if canMoveDown {
            Button("Move Down", systemImage: "arrow.down") { moveStep(step, delta: 1) }
          }
          if step.isShared && draftSteps.contains(where: { $0.kind == .splitByPlatform }) {
            Button("Move Below Split…", systemImage: "arrow.triangle.branch") {
              pendingSplitMove = WorkflowGraphValidator.previewMoveBelowSplit(stepID: step.id, in: draftSteps)
            }
          }
          Divider()
          Button("Remove Step", systemImage: "trash", role: .destructive) {
            removeStep(step)
          }
        } label: {
          Image(systemName: "ellipsis.circle")
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(isSelected ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.22), lineWidth: isSelected ? 1.5 : 0.75))
    .contentShape(Rectangle())
    .onTapGesture { studio.selectedStepID = step.id }
  }

  private var stepInspectorPane: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("STEP INSPECTOR")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)

        if let idx = draftSteps.firstIndex(where: { $0.id == studio.selectedStepID }) {
          let step = draftSteps[idx]
          let result = studio.activeRun?.result(for: step.id)

          VStack(alignment: .leading, spacing: 4) {
            Label(step.displayLabel, systemImage: step.kind.symbolName)
              .font(.headline)
            Text(step.kind.subtitle)
              .font(.caption)
              .foregroundStyle(.secondary)
          }

          if step.kind == .translate {
            Picker("Target Language", selection: Binding(
              get: { draftSteps[idx].targetLanguageCode ?? "ja" },
              set: {
                draftSteps[idx].targetLanguageCode = $0
                draftSteps[idx].title = "Translate → \(Language.named(code: $0).name)"
                hasUnsavedChanges = true
              }
            )) {
              ForEach(Language.all) { lang in
                Text(lang.name).tag(lang.code)
              }
            }
          }

          if step.kind == .rewrite {
            Picker("Tone", selection: Binding(
              get: { Tone(rawValue: draftSteps[idx].toneRaw ?? "") ?? .natural },
              set: { draftSteps[idx].toneRaw = $0.rawValue; hasUnsavedChanges = true }
            )) {
              ForEach(Tone.allCases) { tone in
                Text(tone.title).tag(tone)
              }
            }
          }

          if step.kind == .generateVideo || step.kind == .generateMusic {
            Picker("Location", selection: Binding(
              get: { draftSteps[idx].generationLocation },
              set: { draftSteps[idx].generationLocation = $0; hasUnsavedChanges = true }
            )) {
              ForEach(MediaGenerationLocation.allCases, id: \.self) { loc in
                Text(loc.displayName).tag(loc)
              }
            }
            Stepper(
              "Duration: \(draftSteps[idx].durationSeconds ?? 10)s",
              value: Binding(
                get: { draftSteps[idx].durationSeconds ?? 10 },
                set: { draftSteps[idx].durationSeconds = $0; hasUnsavedChanges = true }
              ),
              in: 5...60,
              step: 5
            )
          }

          if step.kind != .originalText && step.kind != .splitByPlatform {
            VStack(alignment: .leading, spacing: 6) {
              Text("Instructions")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
              TextEditor(text: Binding(
                get: { draftSteps[idx].instructions },
                set: { draftSteps[idx].instructions = $0; hasUnsavedChanges = true }
              ))
              .font(.callout)
              .frame(height: 90)
              .padding(6)
              .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
              .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            }

            Toggle("Pause for review before continuing", isOn: Binding(
              get: { draftSteps[idx].requiresReview },
              set: { draftSteps[idx].requiresReview = $0; hasUnsavedChanges = true }
            ))
            .font(.callout)
          }

          // Live step execution state & Film Studio recovery controls (Section 2 Step 4 mockup)
          if let result, let run = studio.activeRun {
            Divider()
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

          if step.kind == .factCheck || step.kind == .findReferences {
            Button("Open Fact Check Claims") {
              showFactCheckSheet = true
            }
            .buttonStyle(.bordered)
          }
        } else {
          Text("Select any step in the workflow to configure instructions, language, model, or inspect recovery status.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      }
      .padding(18)
    }
    .background(.background.secondary.opacity(0.45))
  }

  private var resolvedBranchPlatforms: [PublishingPlatform] {
    var list = draftSteps.first(where: { $0.kind == .splitByPlatform })?.splitPlatforms ?? []
    for step in draftSteps {
      if let p = step.branchPlatform, !list.contains(p) { list.append(p) }
    }
    return list
  }

  private func loadStepsFromSelectedWorkflow() {
    draftSteps = studio.selectedWorkflow?.currentVersion?.steps ?? StarterFlows.multilingualLaunchSteps()
    hasUnsavedChanges = false
    if studio.selectedStepID == nil || !draftSteps.contains(where: { $0.id == studio.selectedStepID }) {
      studio.selectedStepID = draftSteps.first?.id
    }
  }

  private func appendStep(kind: StepKind, to branch: PublishingPlatform?) {
    let existing = draftSteps.filter { $0.branchPlatform == branch }.sorted { $0.orderIndex < $1.orderIndex }
    let nextOrder = existing.count
    var step = WorkflowStepDefinition(kind: kind, branchPlatform: branch, orderIndex: nextOrder)
    if kind == .translate {
      step.targetLanguageCode = "ja"
      step.title = "Translate → Japanese"
    }
    if kind == .splitByPlatform {
      step.splitPlatforms = [.x, .linkedin, .youtube]
    }
    draftSteps.append(step)
    studio.selectedStepID = step.id
    hasUnsavedChanges = true
  }

  private func moveStep(_ step: WorkflowStepDefinition, delta: Int) {
    var group = draftSteps.filter { $0.branchPlatform == step.branchPlatform }.sorted { $0.orderIndex < $1.orderIndex }
    guard let idx = group.firstIndex(where: { $0.id == step.id }) else { return }
    let target = idx + delta
    guard target >= 0, target < group.count else { return }
    // Crossing Split by Platform requires explicit confirmation sheet
    if step.branchPlatform == nil && group[target].kind == .splitByPlatform && delta > 0 {
      pendingSplitMove = WorkflowGraphValidator.previewMoveBelowSplit(stepID: step.id, in: draftSteps)
      return
    }
    group.swapAt(idx, target)
    for (newIdx, var s) in group.enumerated() {
      s.orderIndex = newIdx
      if let globalIdx = draftSteps.firstIndex(where: { $0.id == s.id }) {
        draftSteps[globalIdx] = s
      }
    }
    hasUnsavedChanges = true
  }

  private func removeStep(_ step: WorkflowStepDefinition) {
    draftSteps.removeAll { $0.id == step.id }
    hasUnsavedChanges = true
    if studio.selectedStepID == step.id {
      studio.selectedStepID = draftSteps.first?.id
    }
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

extension SplitMovePreview: Identifiable {
  var id: UUID { step.id }
}

// MARK: - Dedicated Full-Height Sheets for Flow CUD Actions

struct AddStepSheet: View {
  @Environment(\.dismiss) private var dismiss
  let targetBranch: PublishingPlatform?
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
              && (targetBranch == nil || kind != .splitByPlatform)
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

            HStack(spacing: 10) {
              if let url = URL(string: ref.sourceURL), !ref.sourceURL.isEmpty {
                Link("View Source", destination: url).font(.caption)
              }
              if ref.status == .conflicting, let conflict = ref.conflictingPassage {
                Text("Conflict: \(conflict)").font(.caption2).foregroundStyle(.orange)
              }
              Spacer()
              if ref.requiresAttention {
                Button("Mark Reviewed") {
                  ref.isResolved = true
                  try? studio.context.save()
                  studio.reloadAll()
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
