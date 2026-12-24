import SwiftUI

/// Everything the draft cites. Adding and editing each have their own page.
struct DraftReferencesSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let draft: ContentDraft
  @State private var path: [DraftReference]
  @State private var removing: DraftReference?
  @State private var model: ModelRef?
  @State private var checking: [DraftReference] = []
  @State private var progress = 0
  @State private var results: [UUID: [VerifiedClaimPayload]] = [:]

  /// The preview's Edit action goes straight to its reference.
  init(draft: ContentDraft, opening id: UUID? = nil) {
    self.draft = draft
    _path = State(initialValue: draft.references.filter { $0.id == id })
  }

  var body: some View {
    let references = draft.references
    NavigationStack(path: $path) {
      List(references) { reference in
        row(reference)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if !references.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              StepModelPicker(kind: .text, purpose: .rewrite, selected: model, inline: true,
                              defaultTitle: "Last rewrite model") { model = $0 }
              Spacer(minLength: 12)
              Button("Add Reference", systemImage: "plus") { path = [DraftReference()] }
                .fixedSize()
              Button("Check All", systemImage: "checkmark.shield") { checking = references }
                .fixedSize()
                .disabled(!studio.storageHealth.isPersistent)
                .help("Check all references in this draft")
            }
            if references.contains(where: { $0.webURL == nil }) {
              Text("Each reference without a link uses up to three Flowcy searches when signed in.")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
          .padding(16)
          .background(.bar)
        }
      }
      .overlay {
        if references.isEmpty {
          ContentUnavailableView {
            Label("No References", systemImage: "quote.opening")
          } description: {
            Text("Keep the sources for this draft here, then select text in the editor to link it to one.")
          } actions: {
            Button("Add Reference") { path = [DraftReference()] }.buttonStyle(.borderedProminent)
          }
        }
      }
      .navigationTitle("References")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
      }
      .navigationDestination(for: DraftReference.self) { reference in
        DraftReferenceEditor(reference: reference, isNew: !references.contains { $0.id == reference.id },
                             onCancel: { path = [] }) { edited in
          studio.saveReference(edited, in: draft)
          path = []
        }
        .navigationBarBackButtonHidden()
      }
    }
    .frame(minWidth: 520, idealWidth: 580, maxWidth: .infinity, minHeight: 460, idealHeight: 540, maxHeight: .infinity)
    .disabled(!checking.isEmpty)
    .overlay {
      if !checking.isEmpty {
        VStack(spacing: 12) {
          ProgressView("Checking reference \(progress + 1) of \(checking.count)…",
                       value: Double(progress), total: Double(checking.count))
          Button("Cancel") { checking = [] }.keyboardShortcut(.cancelAction)
        }
        .frame(width: 230)
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
      }
    }
    .task(id: checking) { await check(checking) }
    .onChange(of: draft.originalText) { checking = []; results = [:] }
    .onChange(of: references) { old, new in
      checking = []
      for reference in old where !new.contains(reference) { results[reference.id] = nil }
    }
    .confirmationDialog("Remove “\(removing?.displayTitle ?? "")”?",
                        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                        titleVisibility: .visible) {
      Button("Remove Reference", role: .destructive) {
        if let removing { studio.removeReference(removing, from: draft) }
        removing = nil
      }
    } message: {
      Text("Text linked to this reference stays in the draft without the link.")
    }
  }

  private func check(_ references: [DraftReference]) async {
    guard !references.isEmpty else { progress = 0; return }
    let inputs = ResearchService.referenceChecks(for: references, draftID: draft.id, markdown: draft.originalText, model: model)
    for (index, reference) in references.enumerated() {
      guard !Task.isCancelled else { return }
      progress = index
      do {
        let output = try await studio.workflowEngine.executor.execute(inputs[index])
        guard !Task.isCancelled else { return }
        results[reference.id] = output.references
      } catch {
        guard !Task.isCancelled else { return }
        results[reference.id] = [ResearchService.unavailable(reference.displayTitle, error.localizedDescription)]
      }
    }
    checking = []
  }

  private func row(_ reference: DraftReference) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 12) {
        DraftReferencePreviewButton(reference: reference, edit: { path = [reference] }) {
          summary(reference)
        }
        if let url = reference.webURL {
          Link(destination: url) { Label("Open Source", systemImage: "arrow.up.right.square") }
            .labelStyle(.iconOnly)
            .help("Open in your browser")
        }
        Menu {
          actions(reference)
        } label: {
          Label("Actions for \(reference.displayTitle)", systemImage: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .labelStyle(.iconOnly)
        .fixedSize()
      }
      if let findings = results[reference.id] {
        ReferenceCheckResult(findings: findings)
      }
    }
    .padding(.vertical, 8)
    .contentShape(Rectangle())
    .contextMenu { actions(reference) }
  }

  private func summary(_ reference: DraftReference) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: reference.webURL == nil ? "book.closed" : "globe")
        .foregroundStyle(.tint)
        .frame(width: 22, height: 20)
      VStack(alignment: .leading, spacing: 4) {
        Text(reference.displayTitle).font(.headline).lineLimit(2)
        if !reference.quote.isEmpty {
          Text("“\(reference.quote)”").font(.callout).lineLimit(3)
        }
        if !reference.note.isEmpty {
          Text(reference.note).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
        let links = draft.linkCount(to: reference)
        Text([reference.webURL?.host, links == 0 ? "Not linked" : "Linked \(links)×", reference.addedBy == .user ? nil : reference.addedBy.title]
          .compactMap { $0 }.joined(separator: " · "))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
  }

  @ViewBuilder
  private func actions(_ reference: DraftReference) -> some View {
    Button("Check Reference", systemImage: "checkmark.shield") { checking = [reference] }
      .disabled(!studio.storageHealth.isPersistent)
    Divider()
    Button("Edit…", systemImage: "pencil") { path = [reference] }
    Button("Remove…", systemImage: "trash", role: .destructive) { removing = reference }
  }
}

private struct ReferenceCheckResult: View {
  let findings: [VerifiedClaimPayload]
  @State private var expanded = false

  var body: some View {
    if let finding = findings.first(where: { $0.status.isWarning }) ?? findings.first {
      Button { expanded.toggle() } label: {
        HStack(spacing: 8) {
          Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.caption.bold()).foregroundStyle(.secondary).frame(width: 22)
          Label(finding.status.displayName, systemImage: finding.status.symbolName)
            .foregroundStyle(finding.status.isWarning ? Color.orange : .green)
            .fixedSize()
          Text(expanded ? "Hide evidence" : finding.summary)
            .lineLimit(1).foregroundStyle(.secondary)
          Spacer(minLength: 0)
        }
        .font(.callout)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help(expanded ? "Hide evidence" : "Show evidence")
      if expanded {
        ForEach(Array(findings.enumerated()), id: \.offset) { _, ref in
          WritingEvidenceRow(ref: ref).padding(.leading, 32)
        }
      }
    }
  }
}
