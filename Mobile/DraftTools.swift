import SwiftUI

/// Everything the draft cites. Adding and editing each have their own page.
struct DraftReferences: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let draft: ContentDraft
  @State private var path: [DraftReference] = []
  @State private var removing: DraftReference?
  @State private var checking: [DraftReference] = []
  @State private var progress = 0
  @State private var results: [UUID: [VerifiedClaimPayload]] = [:]

  var body: some View {
    let references = draft.references
    NavigationStack(path: $path) {
      List {
        ForEach(references) { reference in
          Section { row(reference) }
        }
      }
      .listSectionSpacing(.compact)
      .overlay {
        if references.isEmpty {
          ContentUnavailableView {
            Label("No References", systemImage: "quote.opening")
          } description: {
            Text("Keep the sources for this draft here, then select text in the editor to link it to one.")
          } actions: { Button("Add Reference") { path = [DraftReference()] }.buttonStyle(.borderedProminent) }
        }
      }
      .navigationTitle("References").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
        ToolbarItemGroup(placement: .primaryAction) {
          Button("Check All", systemImage: "checkmark.shield") { checking = references }
            .disabled(references.isEmpty || !studio.storageHealth.isPersistent)
          Button("Add Reference", systemImage: "plus") { path = [DraftReference()] }
        }
      }
      .navigationDestination(for: DraftReference.self) { reference in
        DraftReferenceEditor(reference: reference, isNew: !references.contains { $0.id == reference.id },
                             onCancel: { path = [] }) { edited in
          studio.saveReference(edited, in: draft)
          path = []
        }.navigationBarBackButtonHidden()
      }
    }
    .disabled(!checking.isEmpty)
    .overlay {
      if !checking.isEmpty {
        VStack(spacing: 14) {
          ProgressView("Checking reference \(progress + 1) of \(checking.count)…", value: Double(progress), total: Double(checking.count))
          Button("Cancel") { checking = [] }
        }
        .frame(width: 240).padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
      }
    }
    .interactiveDismissDisabled(!checking.isEmpty)
    .task(id: checking) { await check(checking) }
    .onChange(of: draft.originalText) { checking = []; results = [:] }
    .onChange(of: references) { old, new in
      checking = []
      for reference in old where !new.contains(reference) { results[reference.id] = nil }
    }
    .confirmationDialog("Remove “\(removing?.displayTitle ?? "")”?",
                        isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
      Button("Remove Reference", role: .destructive) {
        if let removing { studio.removeReference(removing, from: draft) }
        removing = nil
      }
    } message: { Text("Text linked to this reference stays in the draft without the link.") }
    .modifier(StatusOverlay())
  }

  @ViewBuilder private func row(_ reference: DraftReference) -> some View {
    HStack(alignment: .top, spacing: 12) {
      DraftReferencePreviewButton(reference: reference, edit: { path = [reference] }) {
        HStack(alignment: .top, spacing: 12) {
          Image(systemName: reference.webURL == nil ? "book.closed" : "globe").foregroundStyle(.tint).frame(width: 24)
          VStack(alignment: .leading, spacing: 4) {
            Text(reference.displayTitle).font(.headline).foregroundStyle(Color.primary).lineLimit(2)
            if !reference.quote.isEmpty { Text("“\(reference.quote)”").font(.subheadline).foregroundStyle(Color.primary).lineLimit(3) }
            if !reference.note.isEmpty { Text(reference.note).font(.subheadline).foregroundStyle(Color.secondary).lineLimit(2) }
            let links = draft.linkCount(to: reference)
            Text([reference.webURL?.host, links == 0 ? "Not linked" : "Linked \(links)×", reference.addedBy == .user ? nil : reference.addedBy.title]
              .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Color.secondary)
          }
          Spacer(minLength: 0)
        }
      }
      .accessibilityIdentifier("reference." + reference.displayTitle)
      Menu("Actions for \(reference.displayTitle)", systemImage: "ellipsis") { actions(reference) }
        .labelStyle(.iconOnly).frame(minWidth: 36, minHeight: 36)
    }
    .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { removing = reference }.tint(.red) }
    .contextMenu { actions(reference) }
    if let findings = results[reference.id], let finding = findings.first(where: { $0.status.isWarning }) ?? findings.first {
      DisclosureGroup {
        ForEach(Array(findings.enumerated()), id: \.offset) { WritingEvidenceRow(ref: $1) }
      } label: {
        Label(finding.status.displayName, systemImage: finding.status.symbolName)
          .foregroundStyle(finding.status.isWarning ? Color.orange : .green)
      }.font(.subheadline)
    }
  }

  @ViewBuilder private func actions(_ reference: DraftReference) -> some View {
    if let url = reference.webURL { Link(destination: url) { Label("Open Source", systemImage: "safari") } }
    Button("Check Reference", systemImage: "checkmark.shield") { checking = [reference] }.disabled(!studio.storageHealth.isPersistent)
    Button("Edit", systemImage: "pencil") { path = [reference] }
    Button("Remove…", systemImage: "trash", role: .destructive) { removing = reference }
  }

  private func check(_ references: [DraftReference]) async {
    guard !references.isEmpty else { progress = 0; return }
    let inputs = ResearchService.referenceChecks(for: references, draftID: draft.id, markdown: draft.originalText, model: nil)
    for (index, reference) in references.enumerated() {
      guard !Task.isCancelled else { return }
      progress = index
      do {
        let findings = try await studio.check(inputs[index]).references
        guard !Task.isCancelled else { return }
        results[reference.id] = findings
      } catch {
        guard !Task.isCancelled else { return }
        results[reference.id] = [ResearchService.unavailable(reference.displayTitle, error.localizedDescription)]
      }
    }
    Haptics.success()
    checking = []
  }
}

// MARK: - Version history

struct DraftHistory: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let draft: ContentDraft
  @State private var versions: [DraftVersion] = []

  var body: some View {
    NavigationStack {
      List(versions) { version in
        NavigationLink {
          VersionDetail(draft: draft, version: version, previous: versions.first { $0.number < version.number }) {
            studio.restoreVersion(version, of: draft)
            dismiss()
          }
        } label: {
          Label {
            VStack(alignment: .leading, spacing: 3) {
              Text("Version \(version.number)").font(.headline)
              Text(version.note.isEmpty ? version.source.title : version.note).font(.subheadline).lineLimit(2)
              Text(version.createdAt, format: .relative(presentation: .named)).font(.caption)
            }.foregroundStyle(.secondary)
          } icon: { Image(systemName: version.source.symbolName) }
        }
      }
      .overlay {
        if versions.isEmpty {
          ContentUnavailableView("No Versions Yet", systemImage: "clock.arrow.circlepath",
                                 description: Text("A version is saved whenever the assistant or a flow changes this draft."))
        }
      }
      .navigationTitle("Version History").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
    }
    .task(id: draft.updatedAt) { versions = draft.versions(in: studio.context) }
  }
}

private struct VersionDetail: View {
  let draft: ContentDraft
  let version: DraftVersion
  let previous: DraftVersion?
  let restore: () -> Void
  @State private var comparesCurrent = false
  @State private var confirming = false

  var body: some View {
    let diff = comparesCurrent ? TextDiff(from: version.text, to: draft.originalText)
      : TextDiff(from: previous?.text ?? "", to: version.text)
    let isCurrent = version.text == draft.originalText && version.title == draft.title
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Picker("Compare", selection: $comparesCurrent) {
          Text("This version").tag(false)
          Text("Since then").tag(true)
        }.pickerStyle(.segmented)
        HStack(alignment: .firstTextBaseline) {
          Text(version.title.isEmpty ? "Untitled Draft" : version.title).font(.title3.bold())
          Spacer()
          DraftDiffCounts(diff: diff)
        }
        DraftDiffView(diff: diff)
        Text(isCurrent ? "This is the current draft." : "Restoring adds a new version. Nothing is lost.")
          .font(.footnote).foregroundStyle(Color.secondary)
      }.padding(20)
    }
    .navigationTitle("Version \(version.number)").navigationBarTitleDisplayMode(.inline)
    .toolbar { Button("Restore") { confirming = true }.disabled(isCurrent) }
    .confirmationDialog("Restore version \(version.number)?", isPresented: $confirming, titleVisibility: .visible) {
      Button("Restore", action: restore)
    } message: { Text("The current text stays in the version history.") }
  }
}

// MARK: - Writing check

struct WritingCheck: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let draft: ContentDraft
  @State private var kind = StepKind.grammarFix
  @State private var pages = ""
  @State private var running: Task<Void, Never>?
  @State private var failure: String?
  @State private var review: [Review] = []
  private static let kinds: [StepKind] = [.grammarFix, .webCheck, .sourcePageCheck, .newsCheck, .referenceCheck]

  private struct Review: Hashable {
    let source: String
    let markup: String
    let references: [VerifiedClaimPayload]
    static func == (a: Self, b: Self) -> Bool { a.source == b.source && a.markup == b.markup }
    func hash(into hasher: inout Hasher) { hasher.combine(markup) }
  }

  var body: some View {
    NavigationStack(path: $review) {
      List {
        Section {
          ForEach(Self.kinds) { item in
            Button {
              Haptics.select()
              kind = item
            } label: {
              HStack(spacing: 12) {
                Image(systemName: item.symbolName).foregroundStyle(.tint).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                  Text(item.title).foregroundStyle(Color.primary)
                  Text(item.subtitle).font(.footnote).foregroundStyle(Color.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark").foregroundStyle(.tint).opacity(kind == item ? 1 : 0)
              }
            }.accessibilityAddTraits(kind == item ? .isSelected : [])
          }
        } footer: {
          if kind.usesSearch {
            Text("Sends up to three short queries based on your draft to Flowcy. Each query uses one search from your plan.")
          } else { Text("Review each suggestion before applying changes to your draft.") }
        }
        if kind == .sourcePageCheck || kind == .referenceCheck {
          Section {
            TextField("Additional HTTPS page links", text: $pages, axis: .vertical).lineLimit(2...5)
              .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
          } footer: { Text("Links in the draft are included automatically. FineText reads up to five public HTTPS pages.") }
        }
      }
      .disabled(running != nil)
      .navigationTitle("Check Writing").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Run Check", action: run).disabled(running != nil || !studio.storageHealth.isPersistent)
        }
      }
      .navigationDestination(for: Review.self) { item in
        WritingReview(title: kind.title, initial: item.markup, references: item.references) { apply($0, item) }
      }
    }
    .overlay {
      if running != nil {
        ProgressView("Checking writing…").padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
      }
    }
    .onDisappear { running?.cancel() }
    .alert("Couldn’t finish the check", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(failure ?? "") }
    .modifier(StatusOverlay())
  }

  private func run() {
    let source = draft.originalText
    let step = WorkflowStepDefinition(kind: kind, instructions: [.sourcePageCheck, .referenceCheck].contains(kind) ? pages : "")
    let input = StepExecutionInput(runID: UUID(), draftID: draft.id, originalText: source.trimmed, upstreamText: source.trimmed,
                                   step: step, upstreamReferences: [], upstreamMediaIDs: [], existingFilmID: nil, existingItemID: nil,
                                   existingJobID: nil)
    running = Task {
      defer { running = nil }
      do {
        let output = try await studio.check(input)
        try Task.checkCancellation()
        Haptics.success()
        review = [Review(source: source, markup: output.markup, references: output.references)]
      } catch {
        guard !Task.isCancelled else { return }
        Haptics.failure()
        failure = error.localizedDescription
      }
    }
  }

  private func apply(_ markup: String, _ item: Review) {
    guard draft.originalText == item.source else {
      return studio.feedback.show("The draft changed. Run the check again.", error: true)
    }
    studio.reviseDraft(draft, text: GrammarMarkup.plainText(markup), source: .user, note: kind.title, message: "Changes applied to draft")
    dismiss()
  }
}

private struct WritingReview: View {
  let title: String
  let initial: String
  let references: [VerifiedClaimPayload]
  let apply: (String) -> Void
  @State private var edited: String?
  @State private var evidence = false

  var body: some View {
    let markup = edited ?? initial
    let count = GrammarMarkup.fixes(in: markup).count
    VStack(alignment: .leading, spacing: 12) {
      if count > 0 {
        Text("Tap a highlighted change to see why, choose an alternative or keep the original.")
          .font(.footnote).foregroundStyle(Color.secondary)
      }
      GrammarCorrectionsView(output: Binding(get: { markup }, set: { edited = $0 }),
                             warnings: references.filter { $0.status.isWarning }.map(\.claimText))
      HStack {
        Text("\(count) suggestion\(count == 1 ? "" : "s")").foregroundStyle(.secondary)
        Spacer()
        if edited != nil { Button("Reset") { edited = nil } }
        if !references.isEmpty { Button("Evidence (\(references.count))") { evidence = true } }
      }.font(.subheadline)
    }
    .padding(16)
    .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    .toolbar { Button("Apply") { apply(markup) }.disabled(count == 0) }
    .sheet(isPresented: $evidence) {
      DismissableStack(title: "Evidence") {
        List(Array(references.enumerated()), id: \.offset) { WritingEvidenceRow(ref: $1) }
      }
    }
  }
}

/// A sheet for reading, with its own Done button.
struct DismissableStack<Content: View>: View {
  @Environment(\.dismiss) private var dismiss
  var title: String?
  @ViewBuilder let content: () -> Content

  var body: some View {
    NavigationStack {
      Group {
        if let title { content().navigationTitle(title) } else { content() }
      }
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
    }
    .modifier(StatusOverlay())
  }
}
