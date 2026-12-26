import SwiftUI

/// Shows which steps fill a card's post. Opens the post content sheet.
struct PostContentSummary: View {
  let plan: PostPlan
  /// The step in the inspector, so its place in the post stands out.
  var selectedStepID: UUID?
  let edit: () -> Void

  var body: some View {
    Button(action: edit) {
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Text(plan.name).font(.caption.weight(.semibold)).lineLimit(1)
          Spacer()
          Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
        }
        .foregroundStyle(.secondary)
        PostContentRows(plan: plan, selectedStepID: selectedStepID).font(.caption)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 9)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Choose which steps fill this post")
    .accessibilityLabel("Edit \(plan.name) post content")
  }
}

/// Stands in for the post on a card that adds nothing to Composer.
struct MissingPostSummary: View {
  let title: String
  let add: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Label("Not added to Composer", systemImage: "tray")
        .font(.caption)
        .foregroundStyle(.secondary)
      Button("Add Compose Post…", systemImage: "plus", action: add)
        .buttonStyle(.borderless)
        .font(.caption.weight(.medium))
        .help("Send this card’s text and media to Composer")
        .accessibilityLabel("Add Compose Post to \(title)")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
  }
}

/// Opens the content of each post on a card.
struct PostContentButtons: View {
  let plans: [PostPlan]
  let edit: (PostPlan) -> Void

  var body: some View {
    ForEach(plans) { plan in
      Button("Edit \(plan.name)…", systemImage: "text.below.photo") { edit(plan) }
    }
  }
}

/// The steps behind a post's title, text and media.
struct PostContentRows: View {
  let plan: PostPlan
  var selectedStepID: UUID?
  private var platform: PublishingPlatform { plan.platform }

  var body: some View {
    if platform.usesTitle {
      row("Title", symbol: "textformat", steps: plan.title.map { [$0] } ?? [],
          value: plan.title?.displayLabel ?? (platform == .flowcyBlog ? "First line of Markdown" : "Start of description"), chosen: plan.title != nil)
    }
    row(platform.textLabel, symbol: "text.alignleft", steps: plan.text.map { [$0] } ?? [],
        value: plan.text?.displayLabel ?? "Original draft", chosen: plan.chosenText != nil)
    row("Media", symbol: "photo", steps: plan.chosenMedia ?? [], value: mediaLabel, chosen: plan.chosenMedia != nil)
  }

  private var mediaLabel: String {
    guard let steps = plan.chosenMedia else {
      if plan.mediaSteps.isEmpty { return "None" }
      // Name the step, so posts on the same card are easy to tell apart.
      guard let step = plan.automaticMedia.last, step.kind != .originalText else { return "Automatic" }
      return "Automatic · \(step.displayLabel)"
    }
    guard let first = steps.first else { return "None" }
    return steps.count == 1 ? first.displayLabel : "\(first.displayLabel) + \(steps.count - 1)"
  }

  private func row(_ title: String, symbol: String, steps: [WorkflowStepDefinition], value: String, chosen: Bool) -> some View {
    let highlighted = steps.contains { $0.id == selectedStepID }
    return HStack(spacing: 6) {
      Image(systemName: symbol).frame(width: 14).foregroundStyle(.secondary)
      Text(title).foregroundStyle(.secondary)
      Spacer(minLength: 8)
      Text(value)
        .fontWeight(chosen || highlighted ? .medium : .regular)
        .foregroundStyle(highlighted ? Color.accentColor : chosen ? .primary : .secondary)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .accessibilityElement(children: .combine)
  }
}

/// Assigns step outputs to the title, text and media of one post.
struct PostContentSheet: View {
  @Environment(\.dismiss) private var dismiss
  let title: String
  let plan: PostPlan
  let adding: Bool
  let location: (WorkflowStepDefinition) -> String
  let onSave: (PostContent, String) -> Void
  @State private var content: PostContent
  @State private var name: String
  private var platform: PublishingPlatform { plan.platform }

  private enum MediaMode: String, CaseIterable {
    case automatic = "Automatic"
    case steps = "Choose steps"
    case none = "No media"
  }
  @State private var mediaMode: MediaMode

  init(title: String, plan: PostPlan, adding: Bool = false,
       location: @escaping (WorkflowStepDefinition) -> String, onSave: @escaping (PostContent, String) -> Void) {
    self.title = title
    self.plan = plan
    self.adding = adding
    _name = State(initialValue: plan.composer?.postName ?? "")
    self.location = location
    self.onSave = onSave
    // Start from choices that still exist, so a removed step isn't saved again.
    let media = plan.chosenMedia?.map(\.id)
    _content = State(initialValue: PostContent(title: plan.title?.id, text: plan.chosenText?.id, media: media))
    _mediaMode = State(initialValue: media.map { $0.isEmpty ? .none : .steps } ?? .automatic)
  }

  private var edited: PostContent {
    var result = content
    switch mediaMode {
    case .automatic: result.media = nil
    case .none: result.media = []
    case .steps: break
    }
    return result
  }

  private var preview: PostPlan {
    var preview = PostPlan(platform: platform, destination: plan.destination, content: edited, steps: plan.steps)
    preview.segmentStart = plan.segmentStart
    return preview
  }

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          TextField("Name", text: $name, prompt: Text(plan.composer?.postName == nil ? plan.name : platform.displayName))
        } footer: {
          Text("The name identifies this post in Composer. Add a Compose Post step for each post you want.")
        }
        if platform.usesTitle {
          Section {
            stepPicker("Title", selection: $content.title, automatic: platform == .flowcyBlog ? "First line of Markdown" : "Start of description")
          } footer: {
            if !plan.steps.contains(where: { $0.isPostPart == true }) {
              Text("To write a title separately, add a Write Title step to this card.")
            }
          }
        }
        Section {
          stepPicker(platform.textLabel, selection: $content.text,
                     automatic: "Automatic · \(preview.automaticText?.displayLabel ?? "Original draft")")
        }
        Section {
          Picker("Media", selection: $mediaMode) {
            ForEach(MediaMode.allCases, id: \.self) { mode in
              if mode != .steps || !plan.mediaSteps.isEmpty { Text(mode.rawValue).tag(mode) }
            }
          }
          if mediaMode == .steps {
            ForEach(plan.mediaSteps) { step in
              Toggle(isOn: attaches(step)) {
                VStack(alignment: .leading, spacing: 2) {
                  Label(step.displayLabel, systemImage: step.kind.symbolName)
                  Text(position(of: step).map { "\(location(step)) · Attached \($0)" } ?? location(step))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
              .toggleStyle(.checkbox)
            }
          }
        } footer: {
          Text(mediaFooter)
        }
      }
      .formStyle(.grouped)
      .frame(maxHeight: .infinity)
      Divider()
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(adding ? "Add Post" : "Save") {
          onSave(edited, name.trimmed)
          dismiss()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(mediaMode == .steps && (content.media ?? []).isEmpty)
      }
      .padding()
    }
    .frame(width: 480, height: 580)
    .navigationTitle(title)
  }

  private var mediaFooter: String {
    if plan.mediaSteps.isEmpty { return "Add an image or video step to attach its output." }
    switch mediaMode {
    case .automatic:
      if platform == .flowcyBlog {
        return "Attaches the images and the last video. The first image becomes the cover unless you choose one in Composer."
      }
      return "Attaches the last video made since the previous Compose Post step, or every picture when there is no video."
    case .steps: return "Media is attached in the order you select it."
    case .none: return "You can still attach media in Composer."
    }
  }

  private func stepPicker(_ title: String, selection: Binding<UUID?>, automatic: String) -> some View {
    Picker(title, selection: selection) {
      Text(automatic).tag(nil as UUID?)
      Divider()
      ForEach(plan.textSteps) { step in
        Text("\(step.displayLabel) (\(location(step)))").tag(Optional(step.id))
      }
    }
  }

  private func position(of step: WorkflowStepDefinition) -> Int? {
    content.media?.firstIndex(of: step.id).map { $0 + 1 }
  }

  private func attaches(_ step: WorkflowStepDefinition) -> Binding<Bool> {
    Binding(
      get: { content.media?.contains(step.id) == true },
      set: { attach in
        var ids = (content.media ?? []).filter { $0 != step.id }
        if attach { ids.append(step.id) }
        content.media = ids
      }
    )
  }
}
