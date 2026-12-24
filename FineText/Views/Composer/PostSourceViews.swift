import AppKit
import ImageIO
import SwiftUI

/// A post field that can take its text from a step.
enum PostTextField: String, Identifiable {
  case title, text
  var id: Self { self }

  func label(for platform: PublishingPlatform) -> String {
    self == .title ? "Title" : platform.textLabel
  }
}

extension StudioController {
  /// The text a step supplies for a field, formatted for the platform.
  func postText(from step: WorkflowStepDefinition, for field: PostTextField, of composition: PlatformComposition,
                sources: (plan: PostPlan, outputs: RunOutputs)) -> String {
    let raw = sources.outputs.text(of: step.id) ?? ""
    guard field == .text else { return PostContent.title(from: raw) }
    let rewrite = step.kind == .rewrite ? step : sources.plan.destination.rewrite
    let format = PlatformFormattingPolicy.preferredFormat(
      for: composition.platform, presetID: rewrite?.presetID ?? composition.platform.defaultPresetID,
      instructions: rewrite?.instructions, override: rewrite?.outputFormat ?? .automatic)
    return PlatformFormattingPolicy.normalizeOutput(raw, for: format)
  }

  /// The step a field reads from now, whether it was picked here or in the flow.
  func postSource(of field: PostTextField, in composition: PlatformComposition, plan: PostPlan) -> WorkflowStepDefinition? {
    switch field {
    case .title: plan.textStep(composition.titleStepID) ?? plan.title
    case .text: plan.textStep(composition.captionStepID) ?? plan.text
    }
  }

  func usePostText(from step: WorkflowStepDefinition, for field: PostTextField, of composition: PlatformComposition,
                   sources: (plan: PostPlan, outputs: RunOutputs)) {
    let text = postText(from: step, for: field, of: composition, sources: sources)
    composition.prepareForEdit()
    switch field {
    case .title:
      composition.title = text
      composition.titleStepID = step.id == sources.plan.title?.id ? nil : step.id
    case .text:
      composition.caption = text
      composition.captionStepID = step.id == sources.plan.text?.id ? nil : step.id
      if step.kind == .rewrite { composition.lastPresetID = step.presetID }
    }
    try? context.save()
    reloadAll()
    showOverlay("\(field.label(for: composition.platform)) uses “\(step.displayLabel)”", symbol: "checkmark.circle")
  }
}

/// Names the step behind a field and opens its picker.
struct PostSourceButton: View {
  let step: WorkflowStepDefinition?
  let edited: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Label(step.map { "From \($0.displayLabel)\(edited ? " · Edited" : "")" } ?? "Choose Output…",
            systemImage: step?.kind.symbolName ?? "arrow.triangle.branch")
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
    .help("Choose which step’s output to use")
  }
}

/// Lists the text each step wrote, with the full output beside it.
struct PostTextSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(StudioController.self) private var studio
  let field: PostTextField
  let composition: PlatformComposition
  @State private var selectedID: UUID?
  @State private var confirming = false

  var body: some View {
    let sources = studio.postSources(for: composition)
    let steps = sources.map { $0.outputs.writers(in: $0.plan.steps) } ?? []
    let current = sources.flatMap { studio.postSource(of: field, in: composition, plan: $0.plan) }
    let selected = steps.first { $0.id == selectedID }
    let label = field.label(for: composition.platform)
    VStack(spacing: 0) {
      if let sources, !steps.isEmpty {
        HStack(spacing: 0) {
          List(steps, selection: $selectedID) { step in
            Label {
              VStack(alignment: .leading, spacing: 2) {
                Text(step.displayLabel).font(.callout.weight(.medium)).lineLimit(1)
                Text(step.id == current?.id ? "In use" : step.branchPlatform?.displayName ?? "Shared")
                  .font(.caption)
                  .foregroundStyle(step.id == current?.id ? Color.accentColor : .secondary)
              }
            } icon: {
              Image(systemName: step.kind.symbolName)
            }
            .padding(.vertical, 3)
            .tag(step.id)
          }
          .listStyle(.sidebar)
          .frame(width: 230)
          Divider()
          if let selected {
            let text = studio.postText(from: selected, for: field, of: composition, sources: sources)
            ScrollView {
              VStack(alignment: .leading, spacing: 10) {
                Text(field == .title ? "\(text.count) characters" : "\(RewriteWordLimit.count(text)) words · \(text.count) characters")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
                Text(text)
                  .font(field == .title ? .title3.weight(.semibold) : .body)
                  .textSelection(.enabled)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .padding(18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            ContentUnavailableView("Select a Step", systemImage: "text.alignleft")
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
        .frame(maxHeight: .infinity)
      } else {
        ContentUnavailableView("No Step Outputs", systemImage: "text.alignleft",
          description: Text("Run the flow to use its text in this post."))
          .frame(maxHeight: .infinity)
      }
      Divider()
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Use as \(label)") {
          if let sources, isEdited(current: current, sources: sources) { confirming = true } else { use(selected) }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(selected == nil)
      }
      .padding()
    }
    .frame(width: 720, height: 480)
    .navigationTitle("Choose \(label)")
    .onAppear { selectedID = steps.contains { $0.id == current?.id } ? current?.id : steps.last?.id }
    .confirmationDialog("Replace your edited \(label.lowercased())?", isPresented: $confirming, titleVisibility: .visible) {
      Button("Replace", role: .destructive) { use(selected) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("The current text differs from every step’s output and can’t be recovered.")
    }
  }

  /// Text that matches any step can be picked again, so only hand edits need a warning.
  private func isEdited(current: WorkflowStepDefinition?, sources: (plan: PostPlan, outputs: RunOutputs)) -> Bool {
    let text = field == .title ? composition.title : composition.caption
    // An automatic title is the start of the description.
    if text.trimmed.isEmpty || (field == .title && composition.caption.hasPrefix(text)) { return false }
    return !sources.outputs.writers(in: sources.plan.steps).contains {
      studio.postText(from: $0, for: field, of: composition, sources: sources) == text
    }
  }

  private func use(_ step: WorkflowStepDefinition?) {
    guard let step, let sources = studio.postSources(for: composition) else { return }
    studio.usePostText(from: step, for: field, of: composition, sources: sources)
    dismiss()
  }
}

/// A decoded, downsampled picture. The composer can list many full-size renders.
struct ImageThumbnail: View {
  let url: URL
  private static let cache = NSCache<NSURL, NSImage>()
  @State private var image: NSImage?

  var body: some View {
    Color.secondary.opacity(0.12)
      .overlay {
        if let image {
          Image(nsImage: image).resizable().scaledToFill()
        } else {
          Image(systemName: "photo").foregroundStyle(.secondary)
        }
      }
      .clipped()
      .task(id: url) {
        image = Self.cache.object(forKey: url as NSURL)
        guard image == nil else { return }
        let url = url
        let decoded = await Task.detached(priority: .userInitiated) { () -> CGImage? in
          guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
          return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
          ] as CFDictionary)
        }.value
        guard let decoded, !Task.isCancelled else { return }
        let thumbnail = NSImage(cgImage: decoded, size: .zero)
        Self.cache.setObject(thumbnail, forKey: url as NSURL)
        image = thumbnail
      }
  }
}

struct PostMediaThumbnail: View {
  let asset: MediaAsset
  let preview: () -> Void

  var body: some View {
    if asset.kind.isVideoCompatible {
      VideoThumbnail(asset: asset, style: .grid, preview: preview)
    } else if asset.kind == .image {
      ImageThumbnail(url: asset.localURL())
    } else {
      Color.secondary.opacity(0.12)
        .overlay { Image(systemName: asset.kind.symbolName).font(.title3).foregroundStyle(.secondary) }
    }
  }
}

/// The media a post will publish, in order.
struct AttachedMediaStrip<Actions: View>: View {
  let assets: [MediaAsset]
  let source: (MediaAsset) -> String
  let preview: (MediaAsset) -> Void
  let reorder: ([UUID]) -> Void
  @ViewBuilder let actions: (MediaAsset) -> Actions

  var body: some View {
    ScrollView(.horizontal) {
      HStack(alignment: .top, spacing: 10) {
        ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
          VStack(alignment: .leading, spacing: 4) {
            PostMediaThumbnail(asset: asset) { preview(asset) }
              .frame(width: 148, height: 92)
              .clipShape(RoundedRectangle(cornerRadius: 8))
              .overlay(alignment: .topTrailing) {
                Button("Remove \(asset.title)", systemImage: "xmark.circle.fill") {
                  reorder(assets.map(\.id).filter { $0 != asset.id })
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.65))
                .font(.title3)
                .padding(5)
                .help("Remove from post")
              }
            Text(source(asset))
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .frame(width: 148, alignment: .leading)
          }
          .contextMenu {
            if index > 0 { Button("Move Earlier", systemImage: "arrow.left") { move(index, by: -1) } }
            if index + 1 < assets.count { Button("Move Later", systemImage: "arrow.right") { move(index, by: 1) } }
            if assets.count > 1 { Divider() }
            actions(asset)
          }
        }
      }
      .padding(.bottom, 4)
    }
  }

  private func move(_ index: Int, by offset: Int) {
    var ids = assets.map(\.id)
    ids.swapAt(index, index + offset)
    reorder(ids)
  }
}

/// Picks a post's media from the steps on each card, or from earlier work in the library.
struct PostMediaSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(StudioController.self) private var studio
  let composition: PlatformComposition
  @State private var selection: [UUID]
  @State private var scope: Scope
  @State private var previewing: MediaAsset?
  @State private var preparing = false
  @State private var failure: String?

  private enum Scope: String, CaseIterable {
    case run = "This Run"
    case library = "Library"
  }

  private struct Group: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var items: [(asset: MediaAsset, label: String)]
  }

  init(composition: PlatformComposition) {
    self.composition = composition
    _selection = State(initialValue: composition.mediaAssetIDs)
    _scope = State(initialValue: composition.runID == nil ? .library : .run)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        if composition.runID != nil {
          Picker("Show", selection: $scope) {
            ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented)
          .labelsHidden()
          .fixedSize()
        }
        Spacer()
        Button("Import…", systemImage: "plus") { studio.importMediaFile() }
      }
      .padding(16)
      Divider()
      let groups = scope == .run ? runGroups : libraryGroups
      if groups.isEmpty {
        ContentUnavailableView(scope == .run ? "No Media From This Run" : "No Other Media",
          systemImage: "photo.on.rectangle.angled",
          description: Text(scope == .run ? "Add an image or video step to the flow, or import a file."
            : "Images and videos from other drafts and runs appear here."))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 22) {
            ForEach(groups) { section($0) }
          }
          .padding(18)
        }
        .frame(maxHeight: .infinity)
      }
      Divider()
      HStack {
        Text(selection.isEmpty ? "No media selected" : "\(selection.count) selected")
          .font(.callout.monospacedDigit())
          .foregroundStyle(.secondary)
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Done") { Task { await save() } }
          .keyboardShortcut(.defaultAction)
      }
      .padding()
    }
    .frame(minWidth: 620, idealWidth: 720, maxWidth: .infinity, minHeight: 480, idealHeight: 560, maxHeight: .infinity)
    .disabled(preparing)
    .interactiveDismissDisabled(preparing)
    .overlay {
      if preparing {
        ProgressView("Preparing media…").padding(22).background(.regularMaterial, in: .rect(cornerRadius: 12))
      }
    }
    .alert("Couldn’t prepare media", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(failure ?? "") }
    .navigationTitle("Choose Media")
    .sheet(item: $previewing) { VideoPreviewSheet(title: $0.title, url: $0.localURL()) }
  }

  private func section(_ group: Group) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(group.title, systemImage: group.symbol)
        .font(.callout.weight(.semibold))
        .lineLimit(1)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 12)], alignment: .leading, spacing: 12) {
        ForEach(group.items, id: \.asset.id) { item in
          VStack(alignment: .leading, spacing: 5) {
            tile(item.asset, label: item.label)
            Text(item.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        }
      }
    }
  }

  private func tile(_ asset: MediaAsset, label: String) -> some View {
    let position = selection.firstIndex(of: asset.id).map { $0 + 1 }
    return PostMediaThumbnail(asset: asset) { previewing = asset }
      .frame(height: 104)
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8)
        .strokeBorder(position == nil ? Color.secondary.opacity(0.25) : .accentColor, lineWidth: position == nil ? 1 : 3))
      .overlay(alignment: .topLeading) {
        if let position {
          Text("\(position)")
            .font(.caption.weight(.bold).monospacedDigit())
            .foregroundStyle(.white)
            .frame(minWidth: 22, minHeight: 22)
            .background(Color.accentColor, in: Circle())
            .padding(7)
        }
      }
      .contentShape(RoundedRectangle(cornerRadius: 8))
      .onTapGesture { toggle(asset) }
      .help(asset.title)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(label)
      .accessibilityValue(position.map { "Attached \($0)" } ?? "Not attached")
      .accessibilityAddTraits(position == nil ? .isButton : [.isButton, .isSelected])
      .accessibilityAction { toggle(asset) }
  }

  private func toggle(_ asset: MediaAsset) {
    if selection.contains(asset.id) { selection.removeAll { $0 == asset.id } } else { selection.append(asset.id) }
  }

  private func save() async {
    guard !preparing else { return }
    preparing = true
    defer { preparing = false }
    if selection != composition.mediaAssetIDs {
      do {
        let files = try await studio.workflowEngine.postFiles(selection, runID: composition.runID, storageHealth: studio.storageHealth)
        composition.prepareForEdit()
        composition.mediaAssetIDs = files
        try studio.context.save()
      } catch { failure = error.localizedDescription; return }
      studio.reloadAll()
      studio.showOverlay("Updated \(composition.destinationName) media", symbol: "checkmark.circle")
    }
    dismiss()
  }

  /// Voice and music can't be posted. Keep any that an older flow attached so they can be removed.
  private var attachable: [MediaAsset] {
    studio.mediaAssets.filter { $0.kind == .image || $0.kind.isVideoCompatible || composition.mediaAssetIDs.contains($0.id) }
  }

  private var runGroups: [Group] {
    var remaining = attachable.filter { $0.runID == composition.runID }
    var groups: [Group] = []
    if let sources = studio.postSources(for: composition) {
      let kinds = Dictionary(uniqueKeysWithValues: remaining.map { ($0.id, $0.kind) })
      let steps = sources.outputs.steps
      let shared = steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
      let platforms = PublishingPlatform.allCases.filter { platform in steps.contains { $0.branchPlatform == platform } }
      var cards = WorkflowGraphBuilder.branches(for: platforms, in: steps)
        .map { (id: "\($0.id)", title: $0.title, symbol: $0.symbol, steps: $0.steps) }
      cards.append((id: "shared", title: "Shared steps", symbol: "square.stack", steps: shared))
      // Start with the steps that lead to this post. Media from other cards can be reused.
      let own = Set(sources.plan.steps.map(\.id))
      func leadsHere(_ steps: [WorkflowStepDefinition]) -> Bool { steps.contains { own.contains($0.id) } }
      for card in cards.filter({ leadsHere($0.steps) }) + cards.filter({ !leadsHere($0.steps) }) {
        var group = Group(id: card.id, title: card.title, symbol: card.symbol, items: [])
        for step in card.steps {
          for id in sources.outputs.media(madeBy: step.id, kinds: kinds) {
            guard let index = remaining.firstIndex(where: { $0.id == id }) else { continue }
            group.items.append((remaining.remove(at: index), step.displayLabel))
          }
        }
        if !group.items.isEmpty { groups.append(group) }
      }
    }
    if !remaining.isEmpty {
      groups.append(Group(id: "other", title: groups.isEmpty ? "This run" : "Imports and earlier versions",
                          symbol: "clock.arrow.circlepath", items: remaining.map { ($0, $0.title) }))
    }
    return groups
  }

  private var libraryGroups: [Group] {
    let assets = attachable.filter { composition.runID == nil || $0.runID != composition.runID }
      .sorted { $0.createdAt > $1.createdAt }
    // Newest drafts first, following their latest media.
    var order: [UUID?] = []
    for asset in assets where !order.contains(asset.draftID) { order.append(asset.draftID) }
    return order.map { draftID in
      let draft = studio.drafts.first { $0.id == draftID }
      return Group(id: draftID?.uuidString ?? "none", title: draft?.displayTitle ?? "Other media", symbol: "doc.text",
                   items: assets.filter { $0.draftID == draftID }.map { ($0, $0.title) })
    }
  }
}
