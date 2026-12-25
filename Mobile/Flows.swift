import SwiftData
import SwiftUI

struct FlowList: View {
  @Query(filter: #Predicate<Workflow> { !$0.isDeleted }, sort: \Workflow.updatedAt, order: .reverse)
  private var flows: [Workflow]
  @State private var creating = false

  var body: some View {
    List(flows) { flow in
      NavigationLink {
        FlowDetail(flow: flow)
      } label: {
        VStack(alignment: .leading, spacing: 6) {
          Text(flow.name).font(.headline)
          Text(flow.summary.isEmpty ? flow.orderedStepSummary : flow.summary)
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
          Text(flow.targetPlatforms.map(\.displayName).joined(separator: " · ")).font(.caption).foregroundStyle(.tint)
        }.padding(.vertical, 6)
      }
    }
    .overlay {
      if flows.isEmpty {
        ContentUnavailableView("No flows yet", systemImage: "arrow.triangle.branch",
                               description: Text("Use the plus button to create a flow for your drafts."))
      }
    }
    .toolbar { Button("New Flow", systemImage: "plus") { creating = true } }
    .sheet(isPresented: $creating) { FlowEditor() }
  }
}

private struct FlowDetail: View {
  let flow: Workflow
  @Environment(\.modelContext) private var context
  @Environment(\.dismiss) private var dismiss
  @Environment(Feedback.self) private var feedback
  @State private var editing = false
  @State private var deleting = false
  @State private var copying = false

  var body: some View {
    List {
      Section("Version \(flow.currentVersionNumber)") {
        if !flow.summary.isEmpty { Text(flow.summary) }
        if let version = flow.currentVersion {
          ForEach(version.sharedSteps) { stepRow($0) }
        }
      }
      ForEach(flow.targetPlatforms) { platform in
        Section(platform.displayName) {
          ForEach(flow.currentVersion?.branchSteps(for: platform) ?? []) { stepRow($0) }
        }
      }
      Button("Duplicate Flow", systemImage: "doc.on.doc") { copying = true }
      Button("Delete Flow", role: .destructive) { deleting = true }
    }
    .navigationTitle(flow.name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { Button("Edit") { editing = true } }
    .sheet(isPresented: $editing) { FlowEditor(flow: flow) }
    .sheet(isPresented: $copying) { FlowEditor(flow: flow, duplicate: true) }
    .confirmationDialog("Remove this flow? Previous runs will be kept.", isPresented: $deleting, titleVisibility: .visible) {
      Button("Delete Flow", role: .destructive) {
        flow.isDeleted = true
        flow.updatedAt = .now
        if feedback.save(context, "Flow removed") { dismiss() }
      }
    }
  }

  private func stepRow(_ step: WorkflowStepDefinition) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Label(step.displayLabel, systemImage: step.kind.symbolName)
      if !step.instructions.isEmpty { Text(step.instructions).font(.subheadline).foregroundStyle(.secondary) }
      if !MobileTextProvider.supports(step) { Text("Requires Mac").font(.caption).foregroundStyle(.orange) }
    }
  }
}

private struct FlowEditor: View {
  @Environment(\.modelContext) private var context
  @Environment(\.dismiss) private var dismiss
  @Environment(Feedback.self) private var feedback
  let flow: Workflow?
  let duplicate: Bool
  @State private var name: String
  @State private var summary: String
  @State private var steps: [WorkflowStepDefinition]
  @State private var platforms: [PublishingPlatform] = [.x, .linkedin]
  @State private var rewrite = false
  @State private var instructions = ""
  @State private var language: Language?

  init(flow: Workflow? = nil, duplicate: Bool = false) {
    self.flow = flow
    self.duplicate = duplicate
    _name = State(initialValue: (flow?.name ?? "") + (duplicate ? " Copy" : ""))
    _summary = State(initialValue: flow?.summary ?? "")
    _steps = State(initialValue: flow?.currentVersion?.steps ?? [])
  }

  var body: some View {
    EditorSheet(title: duplicate ? "Duplicate Flow" : flow == nil ? "New Flow" : "Edit Flow",
                disabled: name.trimmed.isEmpty || (flow == nil && platforms.isEmpty), save: save) {
      TextField("Flow name", text: $name)
      TextField("Description", text: $summary, axis: .vertical)
      if flow == nil {
        Section("Destinations") { PlatformPicker(platforms: $platforms) }
        Section {
          Picker("Translate", selection: $language) {
            Text("Keep original").tag(nil as Language?)
            ForEach(Language.all) { Text($0.localizedName).tag(Optional($0)) }
          }
          Toggle("Rewrite for each platform", isOn: $rewrite)
          if rewrite { TextField("Rewrite instructions", text: $instructions, axis: .vertical) }
        } footer: { Text("Translation and rewriting use your text model. Leave both off to prepare posts locally.") }
      } else {
        let composed = WorkflowGraphBuilder.addingComposePosts(to: steps)
        if composed.count > steps.count {
          Section {
            Button("Add Compose Post Steps", systemImage: "paperplane") {
              Haptics.success()
              steps = composed
            }
          } footer: {
            Text("Some platforms have no Compose Post step, so they add nothing to Composer.")
          }
        }
        ForEach($steps) { $step in
          if ![.originalText, .splitByPlatform, .compose, .composePost, .updateDraft, .loop].contains(step.kind) {
            Section([step.branchPlatform?.displayName, step.displayLabel].compactMap { $0 }.joined(separator: " · ")) {
              if step.kind == .translate {
                Picker("Language", selection: $step.targetLanguageCode) {
                  ForEach(Language.all) { Text($0.localizedName).tag(Optional($0.code)) }
                }
              }
              if step.kind == .rewrite {
                Picker("Tone", selection: $step.toneRaw) {
                  Text("Default").tag(nil as String?)
                  ForEach(Tone.allCases) { Text($0.title).tag(Optional($0.rawValue)) }
                }
              }
              TextField("Instructions", text: $step.instructions, axis: .vertical).lineLimit(2...8)
            }
          }
        }
      }
    }
  }

  private func newSteps() -> [WorkflowStepDefinition] {
    var result = [WorkflowStepDefinition(kind: .originalText)]
    if let language {
      result.append(.init(kind: .translate, orderIndex: result.count, targetLanguageCode: language.code))
    }
    result.append(.init(kind: .splitByPlatform, orderIndex: result.count, splitPlatforms: platforms))
    for platform in platforms {
      if rewrite {
        result.append(.init(kind: .rewrite, branchPlatform: platform, instructions: instructions,
                            presetID: platform.defaultPresetID))
      }
    }
    return WorkflowGraphBuilder.addingComposePosts(to: result)
  }

  private func save() {
    do {
      let updated = flow == nil ? newSteps() : steps
      let edges = WorkflowGraphBuilder.deriveEdges(from: updated)
      _ = try WorkflowGraphValidator.topologicalOrder(steps: updated, edges: edges)
      if duplicate, let flow {
        let copy = try flow.duplicate(named: name.trimmed, steps: updated)
        copy.summary = summary
        context.insert(copy)
      } else {
        let item = flow ?? Workflow(name: name.trimmed)
        if flow == nil { context.insert(item) } else { item.currentVersionNumber += 1 }
        item.name = name.trimmed
        item.summary = summary
        item.updatedAt = .now
        item.versions.append(WorkflowVersion(workflowID: item.id, versionNumber: item.currentVersionNumber,
                                             steps: updated, edges: edges))
      }
      if feedback.save(context, "Flow saved") { dismiss() }
    } catch { feedback.show(error.localizedDescription, error: true) }
  }
}
