import SwiftUI

/// Toolbar button for switching saved flows, matching the draft picker beside it.
struct FlowPickerToolbar: ViewModifier {
  @Environment(StudioController.self) private var studio
  @Binding var pendingFlow: Workflow?
  let hasUnsavedChanges: Bool
  let onSelect: (Workflow) -> Void
  let onSave: () -> Bool
  let onBrowse: () -> Void
  @State private var showPicker = false
  @State private var picked: Workflow?

  func body(content: Content) -> some View {
    content
      .toolbar {
        ToolbarItem(placement: .navigation) { pickerButton }
      }
      .sheet(isPresented: $showPicker, onDismiss: {
        // The unsaved changes dialog can only appear once the sheet has closed.
        guard let flow = picked else { return }
        picked = nil
        onSelect(flow)
      }) {
        NavigationStack {
          FlowPickerSheet(currentID: studio.selectedWorkflow?.id, onSelect: { picked = $0 }, onBrowse: onBrowse)
        }
        .frame(width: 540, height: 460)
      }
      .confirmationDialog(
        "Save changes to “\(studio.selectedWorkflow?.name ?? "")”?",
        isPresented: Binding(
          get: { pendingFlow != nil },
          set: { if !$0 { pendingFlow = nil } }
        ),
        titleVisibility: .visible,
        presenting: pendingFlow
      ) { flow in
        Button("Save & Switch") {
          if onSave() { studio.selectedWorkflowID = flow.id }
        }
        Button("Discard Changes", role: .destructive) { studio.selectedWorkflowID = flow.id }
        Button("Cancel", role: .cancel) {}
      } message: { flow in
        Text("Switching to “\(flow.name)” closes the flow you’re editing.")
      }
  }

  private var pickerButton: some View {
    let flow = studio.selectedWorkflow
    let title = flow?.name ?? "No flows"
    return Button {
      showPicker = true
    } label: {
      HStack(spacing: 7) {
        Image(systemName: "arrow.triangle.branch")
        Text(title)
          .lineLimit(1)
          .frame(maxWidth: 190, alignment: .leading)
        if let flow {
          Text("v\(flow.currentVersionNumber)")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        Image(systemName: "chevron.down")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
      }
    }
    .disabled(flow == nil)
    .help(flow == nil ? "Create a flow to get started" : "Choose flow · \(title)")
    .accessibilityLabel("Choose flow")
    .accessibilityValue(hasUnsavedChanges ? "\(title), unsaved changes" : title)
  }
}

private struct FlowPickerSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let currentID: UUID?
  let onSelect: (Workflow) -> Void
  let onBrowse: () -> Void
  @State private var searchText = ""

  var body: some View {
    let query = searchText.trimmed
    let flows = query.isEmpty ? studio.activeWorkflows : studio.activeWorkflows.filter { flow in
      flow.name.localizedStandardContains(query) || flow.summary.localizedStandardContains(query)
        || flow.targetPlatforms.contains { $0.displayName.localizedStandardContains(query) }
    }

    VStack(spacing: 0) {
      LibraryColumn(prompt: "Search flows", searchText: $searchText) {
        List {
          ForEach(flows) { row($0) }
        }
        .overlay {
          if flows.isEmpty { ContentUnavailableView.search(text: query) }
        }
      }
      .onSubmit {
        if let flow = flows.first { choose(flow) }
      }
      Divider()
      HStack {
        Button("Browse Saved Flows") {
          onBrowse()
          dismiss()
        }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding()
    }
    .frame(maxHeight: .infinity)
    .navigationTitle("Choose Flow")
  }

  private func row(_ flow: Workflow) -> some View {
    let selected = flow.id == currentID
    let platforms = flow.targetPlatforms.map(\.displayName).joined(separator: " · ")
    return Button {
      choose(flow)
    } label: {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            Text(flow.name).font(.headline)
            Text("v\(flow.currentVersionNumber)")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          }
          Text(platforms.isEmpty ? "No destinations" : platforms)
            .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        Spacer()
        Text(flow.lastUsedAt ?? flow.updatedAt, format: .relative(presentation: .named))
          .font(.caption)
          .foregroundStyle(.secondary)
        Image(systemName: "checkmark")
          .foregroundStyle(.tint)
          .opacity(selected ? 1 : 0)
          .accessibilityHidden(true)
      }
      .padding(.vertical, 6)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func choose(_ flow: Workflow) {
    onSelect(flow)
    dismiss()
  }
}
