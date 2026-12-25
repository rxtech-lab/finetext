import SwiftUI

/// Both the draft and the editor use the same choices before replacing output.
struct WorkflowRerunSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openWindow) private var openWindow
  let request: WorkflowRerunRequest
  @State private var refining = false
  @State private var instructions = ""

  private var run: WorkflowRun { request.run }
  private var step: WorkflowStepDefinition? { request.step }
  private var result: StepResult? { step.flatMap { run.result(for: $0.id) } }
  private var canRefine: Bool {
    if let step { return step.kind.canRefineOutput && result?.hasSavedOutput == true }
    return run.currentResults.contains { $0.stepKind.canRefineOutput && $0.hasSavedOutput }
  }

  private var videoChat: Bool {
    #if os(macOS)
    step?.kind.outputType == .video && VideoRefinement.editableVideo(in: result, assets: studio.mediaAssets) != nil
    #else
    false
    #endif
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if let conflict = request.conflict {
            Label("Output mismatch", systemImage: "exclamationmark.triangle.fill")
              .font(.headline).foregroundStyle(.orange)
            Text(conflict.settingsChanged
                 ? "The step settings have changed. The saved output is still available."
                 : "The input has changed. The saved output was made from the previous input.")
              .foregroundStyle(.secondary)
          }
          if refining {
            Text("What should the agent change?").font(.headline)
            TextField("Describe what to change and what to keep", text: $instructions, axis: .vertical)
              .lineLimit(5...12).textFieldStyle(.roundedBorder)
            Text(step?.usesVideoModel == true || step?.kind.isAudioStep == true
                 ? "The agent revises the production instructions and generates a new take. Generation may use credits."
                 : "Refinement uses the existing output and the latest flow settings. Generation may use credits.")
              .font(.callout).foregroundStyle(.secondary)
          } else {
            if let conflict = request.conflict {
              option("Keep Existing Output", "checkmark.circle", "Use this result as it is and continue the run.") {
                execute(.keep(conflict))
              }
            }
            if canRefine {
              option("Refine with Agent", "sparkles", videoChat
                     ? "Open the existing composition and its video chat."
                     : step == nil ? "Give the agent instructions to revise saved outputs across the flow."
                     : step?.usesVideoModel == true || step?.kind.isAudioStep == true ? "Revise the production instructions for a new take."
                     : "Use the saved result as the starting point for your changes.") {
                #if os(macOS)
                if videoChat, let step {
                  dismiss()
                  openWindow(id: AppNavigation.videoAgentWindowID, value: VideoRefinementTarget(runID: run.id, stepID: step.id))
                  return
                }
                #endif
                refining = true
              }
            }
            option(request.conflict == nil ? "Start Over" : "Regenerate", "arrow.clockwise",
                   step == nil ? "Create a new run using the latest settings. Previous media stays in the library."
                   : "Generate a new result with the latest settings. The current output stays available until it succeeds.") {
              if let step { execute(.replace(step: step.id, refinement: nil)) }
              else { execute(nil) }
            }
            Text("Generation may use credits.").font(.caption).foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle(refining ? "Refine with Agent" : step?.displayLabel ?? "Rerun Flow")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(refining ? "Back" : "Cancel") {
            if refining { refining = false } else { dismiss() }
          }
        }
        if refining {
          ToolbarItem(placement: .confirmationAction) {
            Button(step == nil ? "Refine Flow" : "Refine") {
              execute(.replace(step: step?.id, refinement: instructions.trimmed))
            }.disabled(instructions.trimmed.isEmpty)
          }
        }
      }
    }
    #if os(macOS)
    .frame(width: 500, height: request.conflict == nil ? 330 : 465)
    #else
    .presentationDetents([.large])
    .sensoryFeedback(.selection, trigger: refining)
    #endif
  }

  private func option(_ title: String, _ symbol: String, _ detail: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 14) {
        Image(systemName: symbol).font(.title2).foregroundStyle(Color.accentColor).frame(width: 28)
        VStack(alignment: .leading, spacing: 4) {
          Text(title).font(.headline)
          Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
      }
      .multilineTextAlignment(.leading)
      .padding(14)
      .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
      .contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  private func execute(_ scope: WorkflowExecutionScope?) {
    #if os(iOS)
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    #endif
    dismiss()
    Task {
      guard !studio.isExecutingFlow, let draft = studio.drafts.first(where: { $0.id == run.draftID }) else { return }
      #if os(macOS)
      if let scope { await studio.resumeRun(run, scope: scope) }
      else if studio.activeDraft?.id == draft.id && studio.selectedWorkflow?.id == run.workflowID {
        await studio.runFlowForActiveDraft()
      }
      #else
      if let scope { await studio.resumeRun(run, draft: draft, scope: scope) }
      else { await studio.runFlow(studio.activeWorkflows.first { $0.id == run.workflowID }, draft: draft) }
      #endif
    }
  }
}
