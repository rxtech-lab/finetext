import SwiftUI

struct WritingCheckSheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let draft: ContentDraft
  @State private var selected: StepKind = .grammarFix
  @State private var model: ModelRef?
  @State private var pages = ""
  @State private var result: StepExecutionOutput?
  @State private var running: Task<Void, Never>?
  @State private var failure: String?
  private let checks: [StepKind] = [.grammarFix, .webCheck, .sourcePageCheck, .newsCheck, .referenceCheck]

  var body: some View {
    if let result, let markup = result.correctionMarkup {
      WritingReviewSheet(kind: selected, initial: markup, references: result.references, isWorkflow: false) { edited in
        guard draft.originalText == result.text else {
          studio.showOverlay("The draft changed. Run the check again.", symbol: "exclamationmark.triangle", isError: true)
          return
        }
        draft.originalText = GrammarMarkup.plainText(edited)
        studio.saveDraft(draft, successMessage: "Changes applied to draft")
      }
    } else {
      VStack(spacing: 0) {
        HStack {
          Text("Check Writing").font(.headline)
          Spacer()
          Text(draft.title).lineLimit(1).foregroundStyle(.secondary)
        }.padding(18)
        Divider()
        HStack(spacing: 0) {
          List(checks, selection: $selected) { kind in
            Label(kind.title, systemImage: kind.symbolName).padding(.vertical, 5).tag(kind)
          }
          .listStyle(.sidebar)
          .frame(width: 205)
          Divider()
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              Label(selected.title, systemImage: selected.symbolName).font(.title2.bold())
              Text(selected.subtitle).foregroundStyle(.secondary)
              StepModelPicker(kind: .text, purpose: .rewrite, selected: model) { model = $0 }
              if selected == .sourcePageCheck || selected == .referenceCheck {
                TextField("Additional HTTPS page links", text: $pages, axis: .vertical)
                  .lineLimit(2...4).textFieldStyle(.roundedBorder)
                Text("Links in the draft are included automatically. FineText reads up to five public HTTPS pages.")
                  .font(.callout).foregroundStyle(.secondary)
              }
              if selected.usesSearch { SearchSettingsButton() }
              Divider()
              Text("Review each suggestion before applying changes to your draft.")
                .font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
          }
        }.disabled(running != nil)
        Divider()
        HStack {
          Button("Cancel") { running?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
          Spacer()
          Button("Run Check", action: run).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .disabled(running != nil || draft.originalText.trimmed.isEmpty)
        }.padding(16)
      }
      .frame(width: 720, height: 470)
      .overlay {
        if running != nil {
          ProgressView("Checking writing…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
      }
      .onDisappear { running?.cancel() }
      .alert("Couldn’t finish the check", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        Button("OK", role: .cancel) {}
      } message: { Text(failure ?? "") }
    }
  }

  private func run() {
    let step = WorkflowStepDefinition(kind: selected, instructions: [.sourcePageCheck, .referenceCheck].contains(selected) ? pages : "", modelRef: model)
    let input = StepExecutionInput(runID: UUID(), draftID: draft.id, originalText: draft.originalText, upstreamText: draft.originalText,
                                   step: step, upstreamReferences: [], upstreamMediaIDs: [], existingFilmID: nil, existingItemID: nil, existingJobID: nil)
    running = Task {
      defer { running = nil }
      do {
        let output = try await studio.workflowEngine.executor.execute(input)
        try Task.checkCancellation()
        result = output
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }
}

struct SearchSettingsButton: View {
  @State private var editing = false
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button("Set Up Brave Search…", systemImage: "key") { editing = true }
      Text("Search sends up to three short queries based on your draft to Brave. News covers the past month.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.sheet(isPresented: $editing) { SearchSettingsSheet() }
  }
}

private struct SearchSettingsSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(StudioController.self) private var studio
  @State private var key = Keychain.get(account: EvidenceClient.keyAccount)
  @State private var failed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Brave Search").font(.headline)
      SecureField("Search API key", text: $key).textFieldStyle(.roundedBorder)
      Text("Stored in Keychain for all writing checks. Clear the field and save to remove the key.")
        .foregroundStyle(.secondary)
      Link("Manage Brave Search API keys", destination: URL(string: "https://api-dashboard.search.brave.com/")!)
      Spacer()
      HStack {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("Save") {
          Keychain.set(key.trimmed, account: EvidenceClient.keyAccount)
          guard Keychain.get(account: EvidenceClient.keyAccount) == key.trimmed else { failed = true; return }
          studio.showOverlay("Search settings saved", symbol: "checkmark.circle")
          dismiss()
        }.keyboardShortcut(.defaultAction)
      }
    }.padding(22).frame(width: 430, height: 250)
    .alert("Couldn’t save the key in Keychain", isPresented: $failed) { Button("OK") {} }
  }
}

struct WritingReviewSheet: View {
  @Environment(\.dismiss) private var dismiss
  let kind: StepKind
  let initial: String
  let references: [VerifiedClaimPayload]
  let isWorkflow: Bool
  let apply: (String) -> Void
  @State private var edited: String?
  @State private var preview = false

  var body: some View {
    let markup = edited ?? initial
    let count = GrammarMarkup.fixes(in: markup).count
    VStack(spacing: 0) {
      HStack {
        Label(kind.title, systemImage: kind.symbolName).font(.headline)
        Text("\(count) \(count == 1 ? "suggestion" : "suggestions")").foregroundStyle(.secondary)
        Spacer()
        if edited != nil { Button("Reset") { edited = nil } }
        Toggle("Preview", isOn: $preview).toggleStyle(.switch).controlSize(.small)
      }.padding(18)
      Divider()
      VStack(alignment: .leading, spacing: 10) {
        if preview {
          ScrollView {
            Text(GrammarMarkup.plainText(markup)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
          }.frame(maxHeight: .infinity)
        } else {
          GrammarCorrectionsView(output: Binding(get: { markup }, set: { edited = $0 }),
                                 warnings: references.filter { $0.status.isWarning }.map(\.claimText))
            .font(.system(size: 16))
          if count > 0 {
            Text("Select a highlighted change to see why, choose an alternative or keep the original.")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
        if !references.isEmpty {
          Text("Evidence").font(.headline)
          List(Array(references.enumerated()), id: \.offset) { _, ref in
            VStack(alignment: .leading, spacing: 5) {
              HStack {
                Label(ref.status.displayName, systemImage: ref.status.symbolName)
                  .foregroundStyle(ref.status.isWarning ? Color.orange : .green)
                if let url = URL(string: ref.sourceURL), EvidenceClient.isWebLink(url) {
                  Link(ref.sourceTitle.isEmpty ? url.absoluteString : ref.sourceTitle, destination: url).lineLimit(1)
                }
              }
              Text(ref.claimText).fontWeight(.medium)
              Text(ref.summary)
              if !ref.supportingPassage.isEmpty { Text("“\(ref.supportingPassage)”").foregroundStyle(.secondary) }
            }.padding(.vertical, 5).textSelection(.enabled)
          }.listStyle(.inset).frame(height: 205)
        }
      }.padding(18)
      Divider()
      HStack {
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Button(isWorkflow ? "Approve & Continue" : "Apply to Draft") { apply(markup); dismiss() }
          .disabled(!isWorkflow && count == 0)
          .buttonStyle(.borderedProminent)
      }.padding(16)
    }.frame(width: 720, height: 560)
  }
}
