import SwiftUI

/// Shared by linked text, the references sheet and the assistant's change cards.
struct DraftReferencePopover: View {
  @Environment(\.dismiss) private var dismiss
  let reference: DraftReference
  var edit: (() -> Void)?
  @State private var editing = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ViewThatFits(in: .vertical) {
        details.fixedSize(horizontal: false, vertical: true)
        ScrollView { details }.frame(height: 300)
      }
      .frame(maxHeight: 300)
      .fixedSize(horizontal: false, vertical: true)
      if edit != nil || reference.webURL != nil {
        Divider()
        HStack {
          if edit != nil {
            Button("Edit Reference…") {
              editing = true
              dismiss()
            }
          }
          Spacer()
          if let url = reference.webURL {
            Link(destination: url) { Label("Open Source", systemImage: "arrow.up.right.square") }
          }
        }
      }
    }
    .padding(16)
    #if os(macOS)
    .frame(width: 350)
    .onExitCommand { dismiss() }
    #else
    .frame(idealWidth: 320, maxWidth: 350)
    .presentationCompactAdaptation(.popover)
    #endif
    .onDisappear {
      // Wait for the popover to close before presenting the editor sheet.
      if editing { edit?() }
    }
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(reference.displayTitle, systemImage: reference.webURL == nil ? "book.closed" : "globe")
        .font(.headline)
      if let url = reference.webURL {
        Text(verbatim: url.absoluteString).font(.caption).foregroundStyle(.secondary)
      }
      if !reference.quote.isEmpty {
        Text("“\(reference.quote)”").font(.body)
          .padding(.leading, 10)
          .overlay(alignment: .leading) {
            Capsule().fill(.tint).frame(width: 3)
          }
      }
      if !reference.note.isEmpty {
        Text(reference.note).font(.callout).foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .textSelection(.enabled)
  }
}

struct DraftReferencePreviewButton<Content: View>: View {
  let reference: DraftReference
  var edit: (() -> Void)?
  @ViewBuilder let content: () -> Content
  @State private var showing = false

  var body: some View {
    Button { showing = true } label: {
      content().contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Show reference")
    #if os(iOS)
    .sensoryFeedback(.selection, trigger: showing) { _, presented in presented }
    #endif
    .popover(isPresented: $showing) {
      DraftReferencePopover(reference: reference, edit: edit)
    }
  }
}

/// Fields for one reference. The caller supplies the surrounding sheet or navigation page.
struct DraftReferenceEditor: View {
  @State var reference: DraftReference
  let isNew: Bool
  /// The passage that will link to a new reference.
  var passage: String?
  let onCancel: () -> Void
  let onSave: (DraftReference) -> Void

  private var invalidLink: Bool {
    !reference.url.trimmed.isEmpty && DraftReference.webLink(reference.url) == nil
  }
  private var isEmpty: Bool { reference.title.trimmed.isEmpty && reference.url.trimmed.isEmpty }

  var body: some View {
    Form {
      if let passage {
        Section("Linked text") {
          Text(passage).lineLimit(3).foregroundStyle(.secondary)
        }
      }
      Section {
        TextField("Title", text: $reference.title, prompt: Text("Article, book or interview"))
          .accessibilityIdentifier("reference.title")
        TextField("Link", text: $reference.url, prompt: Text(verbatim: "https://example.com"))
          .accessibilityIdentifier("reference.link")
      } header: {
        Text("Source")
      } footer: {
        if invalidLink {
          Label("Enter a full web address, or leave this blank.", systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
        } else {
          Text("Without a link, only the title appears when you include a reference list in a post.")
        }
      }
      Section("Details") {
        TextField("Quote", text: $reference.quote, prompt: Text("Supporting passage"), axis: .vertical)
          .lineLimit(3...8)
        TextField("Note", text: $reference.note, prompt: Text("Why it matters"), axis: .vertical)
          .lineLimit(2...6)
      }
    }
    .formStyle(.grouped)
    .navigationTitle(isNew ? "Add Reference" : "Edit Reference")
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
      ToolbarItem(placement: .confirmationAction) {
        Button(isNew ? "Add" : "Save") {
          reference.title = reference.title.trimmed
          reference.quote = reference.quote.trimmed
          reference.note = reference.note.trimmed
          onSave(reference)
        }
        .disabled(isEmpty || invalidLink)
      }
    }
  }
}

/// Lists a draft's references for linking the selected text.
struct DraftReferencePicker: View {
  let references: [DraftReference]
  let linked: String?
  let onSelect: (DraftReference) -> Void
  let onAdd: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Link to Reference").font(.headline).padding(12)
      Divider()
      if references.isEmpty {
        Text("This draft has no references yet.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .padding(12)
      } else {
        ScrollView {
          VStack(spacing: 2) {
            ForEach(references) { reference in
              DraftPopoverRow(title: reference.displayTitle, detail: reference.webURL?.host ?? "No link",
                              symbol: reference.linkTarget == linked ? "checkmark" : "quote.opening") { onSelect(reference) }
            }
          }
          .padding(6)
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)
      }
      Divider()
      DraftPopoverRow(title: "Add Reference…", detail: nil, symbol: "plus", action: onAdd).padding(6)
    }
    .frame(width: 290)
  }
}

/// Suggested edits for the selected text. Choosing one adds it to the assistant.
struct DraftAskPopover: View {
  let onSelect: (DraftEditAction, String) -> Void
  @State private var instructions = ""
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        TextField("Describe an edit…", text: $instructions)
          .textFieldStyle(.plain)
          .focused($focused)
          .onSubmit(submit)
        Button("Add Edit", systemImage: "arrow.up.circle.fill", action: submit)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .font(.title3)
          .disabled(instructions.trimmed.isEmpty)
          .help("Add this edit to the assistant")
      }
      .padding(12)
      Divider()
      VStack(spacing: 2) {
        ForEach(DraftEditAction.suggestions) { action in
          DraftPopoverRow(title: action.title, detail: action.detail, symbol: action.symbolName) { onSelect(action, "") }
        }
      }
      .padding(6)
      Divider()
      Text("Edits wait in the assistant until you send them.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(12)
    }
    .frame(width: 290)
    .onAppear { focused = true }
  }

  private func submit() {
    guard !instructions.trimmed.isEmpty else { return }
    onSelect(.custom, instructions.trimmed)
  }
}

private struct DraftPopoverRow: View {
  let title: String
  let detail: String?
  let symbol: String
  let action: () -> Void
  @State private var hover = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: symbol).foregroundStyle(.tint).frame(width: 20)
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.callout.weight(.medium)).lineLimit(1)
          if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(.primary.opacity(hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 7))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
  }
}
