import PhotosUI
import SwiftUI

/// The writing page. Everything else about a draft opens from its toolbar.
struct DraftEditorPage: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(\.scenePhase) private var phase
  @Environment(\.dynamicTypeSize) private var typeSize
  let draft: ContentDraft
  @State private var controller = DraftEditorController()
  @State private var tool: Tool?
  @State private var deleting = false
  @State private var picking = false
  @State private var photo: PhotosPickerItem?
  @State private var saving: Task<Void, Never>?

  private enum Tool: String, Identifiable {
    case references, check, history
    var id: String { rawValue }
  }

  var body: some View {
    @Bindable var controller = controller
    let compact = studio.isCompact
    VStack(spacing: 0) {
      if !compact {
        FormattingBar(controller: controller, compact: false) { picking = true }
        Divider()
      }
      DraftTextEditor(draft: draft, controller: controller, onEdit: edited) {
        DraftHeader(draft: draft, onEdit: edited) { controller.beginEditing() }.dynamicTypeSize(typeSize)
      }
      .popover(item: $controller.preview, attachmentAnchor: .rect(.rect(controller.previewRect))) { reference in
        DraftReferencePopover(reference: reference)
      }
      if compact {
        Divider()
        FormattingBar(controller: controller, compact: true) { picking = true }
      }
    }
    .background(Color(uiColor: .systemBackground))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { toolbar(compact) }
    .sheet(item: $tool) { tool in
      switch tool {
      case .references: DraftReferences(draft: draft)
      case .check: WritingCheck(draft: draft)
      case .history: DraftHistory(draft: draft)
      }
    }
    .sheet(item: $controller.request) { request in
      switch request {
      case .link(let selection, let current):
        LinkSheet(text: selection.text, current: current) { controller.link(selection.range, to: $0) }
      case .ask(let selection): AskSheet(selection: selection) { ask(selection, $0, $1) }
      case .reference(let selection):
        ReferenceLinkSheet(draft: draft, passage: selection.text, linked: controller.style.linkURL) {
          controller.link(selection.range, to: $0)
        }
      }
    }
    .sheet(item: Binding(get: { compact ? studio.panel : nil }, set: { studio.panel = $0 })) { panel in
      Group {
        switch panel {
        case .flow: FlowPanel(draft: draft) { studio.panel = nil }
        case .assistant: AgentPanel { studio.panel = nil }
        }
      }.modifier(StatusOverlay())
    }
    .photosPicker(isPresented: $picking, selection: $photo, matching: .images)
    .task(id: photo) {
      guard let photo else { return }
      let data = try? await photo.loadTransferable(type: Data.self)
      guard !Task.isCancelled else { return }
      if data.map(controller.insertImage) != true { studio.feedback.show("Couldn’t add this image.", error: true) }
      self.photo = nil
    }
    .confirmationDialog("Delete this draft?", isPresented: $deleting, titleVisibility: .visible) {
      Button("Delete Draft", role: .destructive) {
        saving?.cancel()
        studio.deleteDraft(draft)
      }
    } message: { Text("Its version history is deleted too. Existing posts are kept.") }
    .task {
      guard compact, draft.originalText.isEmpty, draft.title.isEmpty else { return }
      // The keyboard would interrupt the push animation.
      try? await Task.sleep(for: .milliseconds(500))
      if !Task.isCancelled { controller.beginEditing() }
    }
    .onChange(of: phase) { if phase != .active { save() } }
    .onDisappear { save() }
  }

  @ToolbarContentBuilder private func toolbar(_ compact: Bool) -> some ToolbarContent {
    if !compact {
      ToolbarItemGroup(placement: .topBarTrailing) { tools }
      ToolbarSpacer(.fixed, placement: .topBarTrailing)
    }
    ToolbarItemGroup(placement: .topBarTrailing) {
      panelButton("Flow", "arrow.triangle.branch", .flow)
      panelButton("Assistant", "sparkles", .assistant).keyboardShortcut("a", modifiers: [.command, .shift])
    }
    ToolbarSpacer(.fixed, placement: .topBarTrailing)
    ToolbarItem(placement: .topBarTrailing) {
      Menu("Draft Actions", systemImage: "ellipsis") {
        if compact { tools }
        Button("Version History", systemImage: "clock.arrow.circlepath") { tool = .history }
        ShareLink("Share Markdown", item: draft.exportMarkdown())
        Divider()
        Button("Delete Draft…", systemImage: "trash", role: .destructive) { deleting = true }
      }
    }
  }

  @ViewBuilder private var tools: some View {
    let count = draft.references.count
    Button(count == 0 ? "References" : "References (\(count))", systemImage: "quote.opening") { tool = .references }
    Button("Check Writing", systemImage: "text.badge.checkmark") { tool = .check }
      .disabled(controller.isEmpty)
  }

  private func panelButton(_ title: String, _ symbol: String, _ panel: DraftPanel) -> some View {
    Button(title, systemImage: symbol) {
      Haptics.select()
      controller.endEditing()
      save()
      studio.panel = studio.panel == panel ? nil : panel
    }
    .tint(studio.panel == panel ? Color.accentColor : nil)
    .accessibilityAddTraits(studio.panel == panel ? .isSelected : [])
    .accessibilityIdentifier("panel." + panel.rawValue)
  }

  private func ask(_ selection: DraftSelection, _ action: DraftEditAction, _ instructions: String) {
    studio.queueAgentEdit(DraftEditRequest(draftID: draft.id, draftTitle: draft.displayTitle, passage: selection.markdown,
                                           preceding: selection.preceding, action: action, instructions: instructions))
    Task {
      // Closing the Ask sheet returns focus to the text, and iPhone can only show one sheet at a time.
      try? await Task.sleep(for: .milliseconds(600))
      controller.endEditing()
      studio.panel = .assistant
    }
  }

  private func edited() {
    draft.updatedAt = .now
    saving?.cancel()
    saving = Task {
      try? await Task.sleep(for: .milliseconds(700))
      if !Task.isCancelled { studio.autosave() }
    }
  }

  private func save() {
    saving?.cancel()
    studio.autosave()
  }
}

/// The title and details above the text. They scroll with it.
private struct DraftHeader: View {
  @Bindable var draft: ContentDraft
  let onEdit: () -> Void
  let onSubmit: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Draft title", text: Binding(get: { draft.title }, set: { value in
        // Return moves on to the text. A title has one paragraph.
        let title = value.replacingOccurrences(of: "\n", with: "")
        if title != draft.title {
          draft.title = title
          onEdit()
        }
        if title != value { onSubmit() }
      }), axis: .vertical)
        .font(.largeTitle.bold())
        .submitLabel(.next)
        .accessibilityIdentifier("draftTitle")
      HStack(spacing: 6) {
        Text(draft.updatedAt, format: .dateTime.month().day().hour().minute())
        Text("·")
        Text(LocalizableKey.characterCount.format(draft.statistics.characters)).monospacedDigit()
      }
      .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
      Divider().padding(.top, 8)
    }
    .padding(.top, 24)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Formatting

private struct FormattingBar: View {
  let controller: DraftEditorController
  let compact: Bool
  let addImage: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      ScrollView(.horizontal) {
        HStack(spacing: 2) {
          blocks
          separator
          item("Bold", "bold", controller.style.isBold) { controller.toggle(\.isBold) }
          item("Italic", "italic", controller.style.isItalic) { controller.toggle(\.isItalic) }
          item("Underline", "underline", controller.style.isUnderline) { controller.toggle(\.isUnderline) }
          item("Strikethrough", "strikethrough", controller.style.isStrikethrough) { controller.toggle(\.isStrikethrough) }
          item("Inline Code", "chevron.left.forwardslash.chevron.right", controller.style.isInlineCode) { controller.toggle(\.isInlineCode) }
          separator
          ForEach([DraftBlockStyle.bulletList, .numberedList, .blockquote]) { block in
            item(block.title, block.symbolName, controller.block == block) { controller.apply(block) }
          }
          separator
          item("Link", "link", controller.style.linkURL != nil) { controller.openLink() }
          item("Link to Reference", "quote.opening") { controller.openReference() }
          item("Add Image", "photo", action: addImage)
          item("Clear Formatting", "eraser") { controller.clearFormatting() }
          separator
          item("Undo", "arrow.uturn.backward") { controller.undo() }.disabled(!controller.canUndo)
          item("Redo", "arrow.uturn.forward") { controller.redo() }.disabled(!controller.canRedo)
        }.padding(.horizontal, 10)
      }
      .scrollIndicators(.hidden)
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      Divider().frame(height: 24)
      HStack(spacing: 2) {
        Button { controller.openAsk() } label: {
          Label("Ask", systemImage: "sparkles").font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).frame(height: 34)
            .background(.tint.opacity(0.13), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).foregroundStyle(.tint)
        .disabled(controller.isEmpty)
        if compact && controller.isEditing {
          item("Hide Keyboard", "keyboard.chevron.compact.down") { controller.endEditing() }
        }
      }.padding(.horizontal, 10)
    }
    .frame(height: 50)
    .background(Color(uiColor: .systemBackground))
    .animation(.snappy, value: controller.isEditing)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Formatting")
  }

  private var blocks: some View {
    Menu {
      Picker("Style", selection: Binding(get: { controller.block }, set: { controller.apply($0) })) {
        ForEach(DraftBlockStyle.allCases) { Label($0.title, systemImage: $0.symbolName).tag($0) }
      }
    } label: {
      HStack(spacing: 5) {
        Text(compact ? controller.block.shortLabel : controller.block.title).font(.subheadline.weight(.medium)).lineLimit(1)
        Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
      }
      .fixedSize()
      .frame(minWidth: compact ? 52 : 112, minHeight: 40)
      .contentShape(Rectangle())
    }
    .foregroundStyle(.primary)
    .accessibilityLabel("Paragraph style, \(controller.block.title)")
    .accessibilityIdentifier("format.block")
  }

  private var separator: some View { Divider().frame(height: 22).padding(.horizontal, 6) }

  private func item(_ title: String, _ symbol: String, _ on: Bool = false, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.body.weight(.medium))
        .foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .frame(width: 40, height: 40)
        .background(.tint.opacity(on ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }
    .buttonStyle(FormatButtonStyle())
    .hoverEffect(.highlight)
    .accessibilityLabel(title)
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

private struct FormatButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(!enabled ? 0.3 : configuration.isPressed ? 0.5 : 1)
  }
}

// MARK: - Sheets for the selected text

private struct LinkSheet: View {
  @Environment(\.dismiss) private var dismiss
  let text: String
  let current: String?
  let onSave: (String?) -> Void
  @State private var address: String

  init(text: String, current: String?, onSave: @escaping (String?) -> Void) {
    self.text = text
    self.current = current
    self.onSave = onSave
    // Links to references without a page aren't addresses anyone can edit.
    _address = State(initialValue: current.flatMap { DraftReferenceLinks.referenceID(from: $0) == nil ? $0 : nil } ?? "")
  }

  var body: some View {
    let url = DraftMarkdown.normalizedURL(from: address)
    EditorSheet(title: current == nil ? "Add Link" : "Edit Link", disabled: address.trimmed.isEmpty || url == nil,
                save: { finish(url?.absoluteString) }) {
      Section("Text") { Text(text).lineLimit(3).foregroundStyle(.secondary) }
      Section("Address") {
        TextField("https://example.com", text: $address)
          .keyboardType(.URL).textContentType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
      }
      if current != nil { Button("Remove Link", role: .destructive) { finish(nil) } }
    }
    .presentationDetents([.medium, .large])
  }

  private func finish(_ target: String?) {
    onSave(target)
    dismiss()
  }
}

/// The same suggestions as the Mac's Ask popover.
private struct AskSheet: View {
  @Environment(\.dismiss) private var dismiss
  let selection: DraftSelection
  let onSelect: (DraftEditAction, String) -> Void
  @State private var instructions = ""

  var body: some View {
    NavigationStack {
      List {
        Section {
          Text(selection.text).lineLimit(3).foregroundStyle(.secondary)
          HStack(alignment: .bottom) {
            TextField("Describe an edit…", text: $instructions, axis: .vertical).lineLimit(1...5)
            Button("Add Edit", systemImage: "arrow.up.circle.fill") { choose(.custom, instructions.trimmed) }
              .labelStyle(.iconOnly).font(.title2).disabled(instructions.trimmed.isEmpty)
          }
        } footer: { Text("Edits wait in the assistant until you send them.") }
        Section("Suggestions") {
          ForEach(DraftEditAction.suggestions) { action in
            Button { choose(action, "") } label: {
              Label {
                VStack(alignment: .leading, spacing: 2) {
                  Text(action.title).foregroundStyle(Color.primary)
                  Text(action.detail).font(.footnote).foregroundStyle(Color.secondary)
                }
              } icon: { Image(systemName: action.symbolName) }
            }
          }
        }
      }
      .navigationTitle("Ask").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
    .presentationDetents([.medium, .large])
  }

  private func choose(_ action: DraftEditAction, _ instructions: String) {
    onSelect(action, instructions)
    dismiss()
  }
}

/// Links the selected text to a saved reference or a new one.
private struct ReferenceLinkSheet: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let draft: ContentDraft
  let passage: String
  let linked: String?
  let onLink: (String?) -> Void
  @State private var adding: [DraftReference] = []

  var body: some View {
    NavigationStack(path: $adding) {
      List {
        Section("Text") { Text(passage).lineLimit(3).foregroundStyle(.secondary) }
        Section("References") {
          ForEach(draft.references) { reference in
            Button { finish(reference.linkTarget) } label: {
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text(reference.displayTitle).foregroundStyle(Color.primary).lineLimit(2)
                  Text(reference.webURL?.host ?? "No link").font(.footnote).foregroundStyle(Color.secondary)
                }
                Spacer(minLength: 0)
                if reference.linkTarget == linked { Image(systemName: "checkmark") }
              }
            }
          }
          Button("Add Reference…", systemImage: "plus") { adding = [DraftReference()] }
        }
        if let linked, draft.reference(forLink: linked) != nil {
          Button("Remove Link", role: .destructive) { finish(nil) }
        }
      }
      .navigationTitle("Link to Reference").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .navigationDestination(for: DraftReference.self) { reference in
        DraftReferenceEditor(reference: reference, isNew: true, passage: passage, onCancel: { adding = [] }) { edited in
          finish(studio.saveReference(edited, in: draft).linkTarget)
        }.navigationBarBackButtonHidden()
      }
    }
    .presentationDetents([.medium, .large])
  }

  private func finish(_ target: String?) {
    onLink(target)
    dismiss()
  }
}
