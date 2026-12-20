import SwiftUI

/// Step 1: Enter original content, choose a saved flow, customize active platforms/branches for this draft, and run.
struct NewTextView: View {
  @Environment(StudioController.self) private var studio
  @State private var showAddTemporaryBranch = false
  @State private var draftTitle = ""
  @State private var originalText = ""

  var body: some View {
    HSplitView {
      mainEditorPane
        .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
      rightInspectorPane
        .frame(minWidth: 260, idealWidth: 300, maxWidth: 360, maxHeight: .infinity)
    }
    .onAppear { syncFromActiveDraft() }
    .onChange(of: studio.activeDraft?.id) { syncFromActiveDraft() }
    .sheet(isPresented: $showAddTemporaryBranch) {
      AddTemporaryBranchSheet { override in
        guard let draft = studio.activeDraft else { return }
        var temp = draft.temporaryBranches
        temp.removeAll { $0.platform == override.platform }
        temp.append(override)
        draft.temporaryBranches = temp
        var enabled = draft.enabledPlatforms
        if !enabled.contains(override.platform) {
          enabled.append(override.platform)
          draft.enabledPlatforms = enabled
        }
        studio.saveDraft(draft)
        studio.showOverlay("Added temporary \(override.platform.displayName) branch (saved flow unchanged)", symbol: "arrow.triangle.branch")
      }
    }
  }

  private var mainEditorPane: some View {
    @Bindable var studio = studio
    let workflow = studio.selectedWorkflow
    let draft = studio.activeDraft

    return VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          // Draft title
          VStack(alignment: .leading, spacing: 6) {
            TextField("Draft title (e.g. Product announcement)", text: $draftTitle)
              .font(.title2.weight(.semibold))
              .textFieldStyle(.plain)
              .onChange(of: draftTitle) { _, newValue in
                draft?.title = newValue
                draft?.updatedAt = .now
              }
            Divider()
          }

          // Saved flow picker + ordered step summary
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
              Text("Flow")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)

              Picker("Saved Flow", selection: Binding(
                get: { studio.selectedWorkflowID ?? studio.activeWorkflows.first?.id },
                set: { newID in
                  studio.selectedWorkflowID = newID
                  if let wf = studio.workflows.first(where: { $0.id == newID }), let draft {
                    draft.selectedWorkflowID = wf.id
                    draft.selectedWorkflowVersionNumber = wf.currentVersionNumber
                    draft.enabledPlatforms = wf.targetPlatforms
                    studio.saveDraft(draft)
                  }
                }
              )) {
                ForEach(studio.activeWorkflows) { wf in
                  Text("\(wf.name) (v\(wf.currentVersionNumber))")
                    .tag(Optional(wf.id))
                }
              }
              .labelsHidden()
              .frame(maxWidth: 320)

              Button("Edit") {
                studio.selectedDestination = .flows
              }
              .buttonStyle(.bordered)
              .controlSize(.regular)

              Spacer()

              Button {
                _ = studio.createNewDraft(title: "", originalText: "")
              } label: {
                Label("New Draft", systemImage: "square.and.pencil")
              }
              .buttonStyle(.borderless)
            }

            if let workflow {
              HStack(spacing: 6) {
                Color.clear.frame(width: 44, height: 1)
                Image(systemName: "arrow.triangle.branch")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                Text(workflow.orderedStepSummary)
                  .font(.callout)
                  .foregroundStyle(.secondary)
              }
            }
          }
          .padding(14)
          .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
          .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6)))

          // Original text editor
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("Original text")
                .font(.subheadline.weight(.semibold))
              Spacer()
              Text("\(originalText.count) characters · Preserved separately from edits")
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            ZStack(alignment: .topLeading) {
              TextEditor(text: $originalText)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(10)
                .onChange(of: originalText) { _, newValue in
                  draft?.originalText = newValue
                  draft?.updatedAt = .now
                }
              if originalText.isEmpty {
                Text("Write or paste your original announcement, article, or script…")
                  .foregroundStyle(.tertiary)
                  .padding(.horizontal, 15)
                  .padding(.vertical, 12)
                  .allowsHitTesting(false)
              }
            }
            .frame(minHeight: 260)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
          }

          // Run for platform selection + temporary branch customization
          VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
              Text("Run for")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

              let candidatePlatforms = orderedCandidatePlatforms(for: draft, workflow: workflow)
              ForEach(candidatePlatforms) { platform in
                let isEnabled = draft?.enabledPlatforms.contains(platform) ?? false
                Toggle(isOn: Binding(
                  get: { isEnabled },
                  set: { checked in
                    guard let draft else { return }
                    var list = draft.enabledPlatforms
                    if checked {
                      if !list.contains(platform) { list.append(platform) }
                    } else {
                      list.removeAll { $0 == platform }
                    }
                    draft.enabledPlatforms = list
                    draft.updatedAt = .now
                    try? studio.context.save()
                  }
                )) {
                  Label(platform.displayName, systemImage: platform.symbolName)
                    .font(.callout)
                }
                .toggleStyle(.checkbox)
              }

              Button {
                showAddTemporaryBranch = true
              } label: {
                Label("Branch", systemImage: "plus")
              }
              .buttonStyle(.bordered)
              .controlSize(.small)
            }

            if let draft, !draft.temporaryBranches.isEmpty {
              HStack(spacing: 8) {
                Image(systemName: "info.circle")
                  .foregroundStyle(.secondary)
                  .font(.caption)
                Text("Temporary branches for this draft only: \(draft.temporaryBranches.map { $0.platform.displayName }.joined(separator: ", ")). Saved flow remains unchanged.")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }
        .padding(24)
      }

      Divider()

      // Action bar
      HStack {
        if let draft {
          Button("Save Draft") {
            studio.saveDraft(draft)
          }
          .buttonStyle(.bordered)

          if !studio.storageHealth.isPersistent {
            Button("Export Draft") {
              studio.exportDraft(draft)
            }
            .buttonStyle(.bordered)
          }
        }

        Spacer()

        if let run = studio.activeRun, run.draftID == studio.activeDraft?.id {
          Button("Review Results") {
            studio.selectedDestination = .composer
          }
          .buttonStyle(.bordered)
        }

        Button {
          Task { await studio.runFlowForActiveDraft() }
        } label: {
          Label("Run Flow", systemImage: "play.fill")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(originalText.trimmed.isEmpty || (draft?.enabledPlatforms.isEmpty ?? true) || !studio.storageHealth.isPersistent)
      }
      .padding(.horizontal, 24)
      .padding(.vertical, 14)
      .background(.bar)
    }
  }

  private var rightInspectorPane: some View {
    let workflow = studio.selectedWorkflow
    return ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Text("FLOW PREVIEW")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)

        if let workflow, let version = workflow.currentVersion {
          VStack(alignment: .leading, spacing: 4) {
            Text(workflow.name)
              .font(.headline)
            Text("Version \(version.versionNumber) · \(version.steps.count) steps")
              .font(.caption)
              .foregroundStyle(.secondary)
          }

          VStack(alignment: .leading, spacing: 8) {
            ForEach(version.sharedSteps) { step in
              HStack(spacing: 8) {
                Image(systemName: step.kind.symbolName)
                  .foregroundStyle(Color.accentColor)
                  .frame(width: 18)
                Text(step.displayLabel)
                  .font(.callout)
                Spacer()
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
              let active = studio.activeDraft?.enabledPlatforms.contains(platform) ?? true
              VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                  Image(systemName: platform.symbolName)
                    .font(.caption)
                  Text(platform.displayName)
                    .font(.caption.weight(.semibold))
                  Spacer()
                  Text(active ? "Active" : "Skipped")
                    .font(.caption2)
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                }
                ForEach(version.branchSteps(for: platform)) { step in
                  HStack(spacing: 6) {
                    Text("•")
                    Text(step.displayLabel)
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  }
                  .padding(.leading, 14)
                }
              }
              .padding(8)
              .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
              .opacity(active ? 1.0 : 0.5)
            }
          }
        }

        Divider()

        VStack(alignment: .leading, spacing: 6) {
          Text("PUBLISHING SAFETY")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Text("Running a flow stops at the Publishing Composer preview. Publishing always requires explicit confirmation.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .padding(18)
    }
    .background(.background.secondary.opacity(0.45))
  }

  private func orderedCandidatePlatforms(for draft: ContentDraft?, workflow: Workflow?) -> [PublishingPlatform] {
    var list: [PublishingPlatform] = workflow?.targetPlatforms ?? [.x, .linkedin, .youtube]
    if let draft {
      for p in draft.enabledPlatforms where !list.contains(p) { list.append(p) }
      for b in draft.temporaryBranches where !list.contains(b.platform) { list.append(b.platform) }
    }
    return list
  }

  private func syncFromActiveDraft() {
    draftTitle = studio.activeDraft?.title ?? ""
    originalText = studio.activeDraft?.originalText ?? ""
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
          ForEach(PublishingPlatform.allCases) { p in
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
