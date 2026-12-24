import SwiftUI

struct DraftUpdateConfiguration: View {
  @Environment(StudioController.self) private var studio
  @Binding var step: WorkflowStepDefinition

  var body: some View {
    let missing = step.targetDraftID != nil && !studio.drafts.contains { $0.id == step.targetDraftID }
    Section {
      Picker("Save to", selection: Binding(get: { step.updateTarget }, set: { step.draftTarget = $0 })) {
        ForEach(DraftUpdateTarget.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      switch step.updateTarget {
      case .input:
        EmptyView()
      case .existing:
        Picker("Draft", selection: $step.targetDraftID) {
          Text("Choose a draft…").tag(nil as UUID?)
          if missing { Text("Draft unavailable").tag(step.targetDraftID).disabled(true) }
          ForEach(studio.drafts) { Text($0.displayTitle).tag(Optional($0.id)) }
        }
      case .new:
        TextField("Title", text: Binding(get: { step.newDraftTitle ?? "" }, set: { step.newDraftTitle = $0.isEmpty ? nil : $0 }),
                  prompt: Text("Draft and flow name"))
      }
    } header: {
      Text("Draft")
    } footer: {
      switch step.updateTarget {
      case .input:
        Text("Replaces the text of the draft you run this flow on.")
      case .existing:
        Text("Replaces that draft’s text on every run.")
      case .new:
        Text("Each run creates one draft. Inside a loop, later passes update it.")
      }
      Text("Every update is saved in the draft’s version history.")
    }
  }
}

struct LoopConfiguration: View {
  @Binding var step: WorkflowStepDefinition
  let siblings: [WorkflowStepDefinition]

  var body: some View {
    let starts = WorkflowGraphBuilder.loopStarts(for: step, in: siblings + [step])
    let valid = starts.contains { $0.id == step.loopStartID }
    Section {
      Picker("Repeat from", selection: $step.loopStartID) {
        if !valid { Text("Choose a step…").tag(step.loopStartID) }
        ForEach(starts) { Text($0.displayLabel).tag(Optional($0.id)) }
      }
      .disabled(starts.isEmpty)
      Stepper(value: Binding(get: { step.loopPasses }, set: { step.loopLimit = $0 }), in: WorkflowStepDefinition.loopPassRange) {
        LabeledContent("Maximum passes", value: "\(step.loopPasses)")
      }
    } header: {
      Text("Loop")
    } footer: {
      if valid {
        Text("The first run counts as a pass. The loop also ends when a pass leaves the text unchanged.")
      } else {
        Label("Place the loop after the writing, check, review or Update Draft steps it should repeat.",
              systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(.orange)
      }
    }
    Section {
      TextField("Goal", text: Binding(get: { step.loopGoal ?? "" }, set: { step.loopGoal = $0.isEmpty ? nil : $0 }),
                prompt: Text("The opening is specific and there’s no filler"), axis: .vertical)
        .lineLimit(3...6)
      if step.loopGoal?.trimmed.isEmpty == false {
        StepModelPicker(kind: .text, purpose: .rewrite, selected: step.modelRef, inline: true,
                        label: "Checking model", defaultTitle: "Last rewrite model") { step.modelRef = $0 }
      }
    } header: {
      Text("Stop when")
    } footer: {
      Text("A model checks the goal after each pass and tells the next one what to improve. Leave it blank to run every pass.")
    }
  }
}

struct LoopPassesSection: View {
  let loop: LoopProgress

  var body: some View {
    Section("Passes") {
      if let outcome = loop.outcome {
        Label(outcome, systemImage: "flag.checkered").font(.callout)
      }
      ForEach(Array(loop.passes.enumerated()), id: \.offset) { index, pass in
        DisclosureGroup {
          VStack(alignment: .leading, spacing: 10) {
            if let feedback = pass.feedback, !feedback.isEmpty {
              Label(feedback, systemImage: "text.bubble").foregroundStyle(.secondary)
            }
            DraftDiffView(diff: TextDiff(from: index == 0 ? loop.source : loop.passes[index - 1].text, to: pass.text))
          }
          .font(.callout)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 4)
        } label: {
          Text("Pass \(index + 1)")
        }
      }
    }
  }
}
