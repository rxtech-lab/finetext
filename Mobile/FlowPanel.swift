import SwiftData
import SwiftUI

/// Title and close button shared by the panels next to the editor.
struct PanelHeader<Actions: View>: View {
  let title: String
  let onClose: () -> Void
  @ViewBuilder let actions: () -> Actions

  var body: some View {
    HStack(spacing: 4) {
      Text(title).font(.headline)
      Spacer(minLength: 8)
      actions()
      Button("Close", systemImage: "xmark", action: onClose).modifier(PanelButton())
    }
    .padding(.leading, 18).padding(.trailing, 10)
    .frame(height: 50)
  }
}

struct PanelButton: ViewModifier {
  func body(content: Content) -> some View {
    content.labelStyle(.iconOnly).font(.body.weight(.medium)).foregroundStyle(.secondary)
      .frame(width: 38, height: 38).contentShape(Rectangle()).hoverEffect(.highlight)
  }
}

/// The draft's flow, platforms, latest run and posts, like the inspector on Mac.
struct FlowPanel: View {
  @Environment(MobileStudio.self) private var studio
  @Query(filter: #Predicate<Workflow> { !$0.isDeleted }, sort: \Workflow.name) private var flows: [Workflow]
  @Query(sort: \WorkflowRun.createdAt, order: .reverse) private var runs: [WorkflowRun]
  @Query(sort: \PlatformComposition.updatedAt, order: .reverse) private var posts: [PlatformComposition]
  let draft: ContentDraft
  let onClose: () -> Void
  @State private var branch: TemporaryBranchOverride?
  @State private var run: WorkflowRun?
  @State private var post: PlatformComposition?
  @State private var composing = false

  var body: some View {
    let flow = flows.first { $0.id == studio.selectedWorkflowID } ?? flows.first
    let version = flow?.currentVersion
    let steps = WorkflowExecutionEngine.effectiveSteps(from: version?.steps ?? [], enabledPlatforms: draft.enabledPlatforms,
                                                       temporaryBranches: draft.temporaryBranches)
    let available = PublishingPlatform.socialPlatforms.filter { platform in !steps.contains { $0.branchPlatform == platform } }
    let draftRuns = runs.filter { $0.draftID == draft.id }
    VStack(spacing: 0) {
      PanelHeader(title: "Flow", onClose: onClose) {}
      Divider()
      List {
        if let latest = draftRuns.first { Section("Latest run") { latestRun(latest) } }
        Section {
          if flows.isEmpty {
            Text("Create a flow in Flows to prepare posts from this draft.").foregroundStyle(.secondary)
          } else {
            Picker("Flow", selection: Binding(get: { flow?.id }, set: { choose($0) })) {
              ForEach(flows) { Text($0.name).tag(Optional($0.id)) }
            }.accessibilityIdentifier("flowPicker")
            ForEach(steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }) { step in
              VStack(alignment: .leading, spacing: 2) {
                Label(step.displayLabel, systemImage: step.kind.symbolName)
                if !MobileTextProvider.supports(step) { Text("Requires Mac").font(.caption).foregroundStyle(.orange) }
              }
            }
          }
        }
        Section("Platforms") {
          ForEach(platforms(flow)) { platform in
            row(platform, steps: steps)
          }
          Button("Add Branch", systemImage: "plus") { branch = available.first.map { TemporaryBranchOverride(platform: $0) } }
            .disabled(available.isEmpty)
        }
        Section {
          ForEach(posts.filter { $0.draftID == draft.id }) { item in
            Button { post = item } label: {
              VStack(alignment: .leading, spacing: 4) {
                HStack {
                  Label(item.destinationName, systemImage: item.destinationSymbol).font(.subheadline.weight(.semibold))
                  Spacer()
                  if item.isLockedAfterPublish { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green) }
                }
                Text(item.title.isEmpty ? item.caption : item.title).font(.footnote).foregroundStyle(Color.secondary).lineLimit(2)
              }.foregroundStyle(Color.primary)
            }.accessibilityIdentifier("post." + item.platformRaw)
          }
          Button("New Post", systemImage: "plus") { composing = true }
        } header: { Text("Posts") } footer: { Text("You’ll review each post before publishing.") }
      }
      .listSectionSpacing(.compact)
      runButton(flow, ran: draftRuns.contains { $0.workflowID == flow?.id })
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .sheet(item: Binding(get: { run == nil ? studio.rerunRequest : nil },
                         set: { studio.rerunRequest = $0 })) { WorkflowRerunSheet(request: $0) }
    .sheet(item: $branch) { item in
      let editing = draft.temporaryBranches.contains { $0.id == item.id }
      BranchEditor(branch: item, platforms: editing ? [item.platform] : available, editing: editing) { save($0, editing: editing) }
    }
    .sheet(item: $run) { item in DismissableStack { RunDetail(run: item) } }
    .sheet(item: $post) { item in DismissableStack { PostDetail(post: item) } }
    .sheet(isPresented: $composing) { PostEditor(draft: draft) }
  }

  private func latestRun(_ run: WorkflowRun) -> some View {
    Group {
      Button { self.run = run } label: {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(run.workflowName).font(.subheadline.weight(.semibold))
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
          }
          ProgressView(value: Double(run.completedStepCount), total: Double(max(1, run.totalActiveStepCount)))
          Text("\(run.status.displayName) · \(run.completedStepCount) of \(run.totalActiveStepCount) complete")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.foregroundStyle(Color.primary)
      }.accessibilityIdentifier("run." + run.statusRaw)
      if [.interrupted, .paused, .stopped, .failed].contains(run.status) {
        Button("Resume Flow", systemImage: "play") { Task { await studio.resumeRun(run, draft: draft) } }
          .disabled(studio.isExecutingFlow)
      }
    }
  }

  private func runButton(_ flow: Workflow?, ran: Bool) -> some View {
    let problem = studio.isExecutingFlow ? nil : studio.flowProblem(for: draft, flow: flow)
    return VStack(spacing: 8) {
      if let problem { Text(problem).font(.footnote).foregroundStyle(Color.secondary).multilineTextAlignment(.center) }
      Button {
        Haptics.tap()
        if studio.isExecutingFlow { studio.stopFlow() }
        else if let prior = runs.first(where: { $0.draftID == draft.id && $0.workflowID == flow?.id }) {
          studio.rerunRequest = WorkflowRerunRequest(run: prior)
        } else { Task { await studio.runFlow(flow, draft: draft) } }
      } label: {
        Label(studio.isExecutingFlow ? "Stop" : ran ? "Rerun Flow" : "Run Flow",
              systemImage: studio.isExecutingFlow ? "stop.fill" : ran ? "arrow.clockwise" : "play.fill")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent).controlSize(.large)
      .tint(studio.isExecutingFlow ? .red : nil)
      .keyboardShortcut(.return, modifiers: .command)
      .disabled(problem != nil)
    }.padding(16)
  }

  private func row(_ platform: PublishingPlatform, steps: [WorkflowStepDefinition]) -> some View {
    let plan = FlowExplainer.Plan(platform: platform, steps: steps)
    let temporary = draft.temporaryBranches.first { $0.platform == platform }
    return Toggle(isOn: Binding(get: { draft.enabledPlatforms.contains(platform) }, set: { on in
      Haptics.select()
      if on { draft.enabledPlatforms.append(platform) } else { draft.enabledPlatforms.removeAll { $0 == platform } }
      studio.autosave()
    })) {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: plan.symbolName)
          .foregroundStyle(.secondary).frame(width: 22)
        VStack(alignment: .leading, spacing: 3) {
          Text(platform == .custom ? "Custom platforms" : platform.displayName)
          if !plan.steps.isEmpty {
            FlowExplanationText(plan: plan)
          }
          if let temporary {
            Button("Edit draft-only branch") { branch = temporary }.font(.caption).buttonStyle(.borderless)
          }
        }
      }
    }
  }

  private func platforms(_ flow: Workflow?) -> [PublishingPlatform] {
    var list = flow?.targetPlatforms ?? [.x, .linkedin, .youtube]
    for platform in draft.enabledPlatforms + draft.temporaryBranches.map(\.platform) where !list.contains(platform) { list.append(platform) }
    return list
  }

  private func choose(_ id: UUID?) {
    guard let flow = flows.first(where: { $0.id == id }) else { return }
    Haptics.select()
    studio.selectedWorkflowID = flow.id
    draft.selectedWorkflowID = flow.id
    draft.selectedWorkflowVersionNumber = flow.currentVersionNumber
    draft.enabledPlatforms = flow.targetPlatforms
    studio.autosave()
  }

  private func save(_ branch: TemporaryBranchOverride, editing: Bool) {
    if let index = draft.temporaryBranches.firstIndex(where: { $0.id == branch.id }) {
      draft.temporaryBranches[index] = branch
    } else {
      draft.temporaryBranches.append(branch)
    }
    if !editing && !draft.enabledPlatforms.contains(branch.platform) { draft.enabledPlatforms.append(branch.platform) }
    let name = branch.platform.displayName
    studio.saveDraft(draft, successMessage: editing ? "Updated \(name) branch" : "Added \(name) to this draft")
  }
}

/// A branch for this draft only. The saved flow stays unchanged.
private struct BranchEditor: View {
  @Environment(\.dismiss) private var dismiss
  @State var branch: TemporaryBranchOverride
  let platforms: [PublishingPlatform]
  let editing: Bool
  let onSave: (TemporaryBranchOverride) -> Void

  var body: some View {
    EditorSheet(title: editing ? "Edit Branch" : "Add Branch", action: editing ? "Save" : "Add", disabled: (branch.wordLimit ?? 1) < 1, save: {
      branch.customInstructions = branch.customInstructions.trimmed
      onSave(branch)
      dismiss()
    }) {
      Section {
        Picker("Platform", selection: $branch.platform) { ForEach(platforms) { PlatformLabel(platform: $0).tag($0) } }
          .disabled(editing)
        Picker("Translate", selection: $branch.languageCode) {
          Text("Keep original").tag(nil as String?)
          ForEach(Language.all) { Text($0.name).tag(Optional($0.code)) }
        }
        LabeledContent("Word limit") {
          TextField("None", value: $branch.wordLimit, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
        }
        TextField("Instructions (optional)", text: $branch.customInstructions, axis: .vertical).lineLimit(3...8)
      } footer: { Text("This branch applies only to the current draft. Your saved flow stays unchanged.") }
    }
  }
}

struct RunDetail: View {
  @Environment(MobileStudio.self) private var studio
  let run: WorkflowRun

  var body: some View {
    @Bindable var studio = studio
    List {
      LabeledContent("Status", value: run.status.displayName)
      ForEach(run.activeSteps) { step in
        if let result = run.result(for: step.id) {
          Section([step.branchPlatform?.displayName, step.displayLabel].compactMap { $0 }.joined(separator: " · ")) {
            Label(result.state.displayName, systemImage: result.state.symbolName)
            if let error = result.errorMessage { Text(error).foregroundStyle(.red) }
            if !result.outputText.isEmpty { Text(result.outputText).textSelection(.enabled) }
            if step.kind.canRefineOutput && result.offersRerun && MobileTextProvider.supports(step) {
              Button("Rerun Step", systemImage: "arrow.clockwise") {
                Haptics.tap()
                studio.rerunRequest = WorkflowRerunRequest(run: run, step: step)
              }.disabled(studio.isExecutingFlow || !run.canRerunStep(step.id))
            }
          }
        }
      }
    }.navigationTitle(run.workflowName)
      .sheet(item: $studio.rerunRequest) { WorkflowRerunSheet(request: $0) }
  }
}
