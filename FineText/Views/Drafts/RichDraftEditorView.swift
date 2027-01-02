import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Rich Draft Editor Controller

@MainActor @Observable final class RichDraftEditorController {
  var showToolbar = false
  var selectionRect: CGRect = .zero
  var blockStyle: DraftBlockStyle = .body
  var isBold = false
  var isItalic = false
  var isUnderline = false
  var isStrikethrough = false
  var isInlineCode = false
  var linkURL: String?
  var isEditingLink = false
  var linkDraftURL = ""
  var isEditorEmpty = true

  /// Popovers opened from the toolbar act on the selection they started with.
  enum Panel { case ask, reference }
  var panel: Panel?
  var newReference: DraftSelection?
  var preview: DraftReference?
  var previewRect: CGRect = .zero
  fileprivate var holdsSelection: Bool { isEditingLink || panel != nil || newReference != nil }

  weak var textView: RichDraftTextView?
  var handle: Handle?
  var commandMenu: DraftCommandMenu?
  var mediaRequest: DraftMediaRequest?
  var researchRequest: DraftResearchRequest?
  var researchActivity: DraftResearchJob?
  @ObservationIgnored var revision = UUID()
  fileprivate weak var scrollView: NSScrollView?
  fileprivate var savedLinkRange: NSRange?

  func applyBlockStyle(_ style: DraftBlockStyle) {
    textView?.applyBlockStyle(style)
    restoreEditorFocus()
  }

  func toggleBold() {
    textView?.toggleInlineStyle(\.isBold)
    restoreEditorFocus()
  }

  func toggleItalic() {
    textView?.toggleInlineStyle(\.isItalic)
    restoreEditorFocus()
  }

  func toggleUnderline() {
    textView?.toggleInlineStyle(\.isUnderline)
    restoreEditorFocus()
  }

  func toggleStrikethrough() {
    textView?.toggleInlineStyle(\.isStrikethrough)
    restoreEditorFocus()
  }

  func toggleInlineCode() {
    textView?.toggleInlineStyle(\.isInlineCode)
    restoreEditorFocus()
  }

  func clearFormatting() {
    textView?.clearSelectionFormatting()
    restoreEditorFocus()
  }

  func open(_ next: Panel) {
    guard let range = textView?.selectedRange(), range.length > 0 else { return }
    savedLinkRange = range
    panel = next
  }

  /// Also runs when a popover is dismissed by clicking elsewhere.
  func closePanel() {
    guard panel != nil else { return }
    panel = nil
    releaseSelection()
  }

  func releaseSelection() {
    guard !holdsSelection else { return }
    savedLinkRange = nil
    refreshToolbarState()
  }

  var canResearchSelection: Bool {
    guard let tv = textView, let storage = tv.textStorage else { return false }
    let range = tv.selectedRange()
    return range.length > 0 && NSMaxRange(range) <= storage.length &&
      !storage.attributedSubstring(from: range).containsAttachments
  }

  var selection: DraftSelection? {
    guard let storage = textView?.textStorage, let range = savedLinkRange ?? textView?.selectedRange(),
          range.length > 0, NSMaxRange(range) <= storage.length else { return nil }
    let markdown = DraftEditorDocument(storage.attributedSubstring(from: range)).markdown
    let start = max(0, range.location - 80)
    let before = (storage.string as NSString).substring(with: NSRange(location: start, length: range.location - start))
    return DraftSelection(range: range, markdown: markdown, preceding: before.replacingOccurrences(of: "\u{FFFC}", with: ""))
  }

  func link(_ range: NSRange, to reference: DraftReference) {
    guard let tv = textView else { return }
    tv.applyLink(reference.linkTarget, in: range)
    restoreEditorFocus()
  }

  func preview(_ reference: DraftReference, at index: Int) {
    guard let tv = textView, let sv = scrollView, let storage = tv.textStorage,
          index >= 0, index < storage.length else { return }
    var range = NSRange()
    guard storage.attribute(.link, at: index, effectiveRange: &range) != nil,
          let rect = selectionRectInScrollView(tv: tv, sv: sv, range: range) else { return }
    showToolbar = false
    previewRect = rect.intersection(sv.bounds)
    preview = reference
  }

  func beginEditingLink() {
    guard let tv = textView else { return }
    let range = tv.selectedRange()
    guard range.length > 0 else { return }
    savedLinkRange = range
    linkDraftURL = linkURL ?? ""
    isEditingLink = true
    showToolbar = true
  }

  func commitLink() {
    guard let tv = textView else {
      cancelLinkEdit()
      return
    }
    let range = savedLinkRange ?? tv.selectedRange()
    let trimmed = linkDraftURL.trimmingCharacters(in: .whitespacesAndNewlines)
    isEditingLink = false
    savedLinkRange = nil
    tv.setSelectedRange(range)
    tv.applyLink(trimmed.isEmpty ? nil : trimmed, in: range)
    restoreEditorFocus()
  }

  func removeLink() {
    guard let tv = textView else {
      cancelLinkEdit()
      return
    }
    let range = savedLinkRange ?? tv.selectedRange()
    isEditingLink = false
    savedLinkRange = nil
    tv.setSelectedRange(range)
    tv.applyLink(nil, in: range)
    restoreEditorFocus()
  }

  func cancelLinkEdit() {
    let range = savedLinkRange
    isEditingLink = false
    savedLinkRange = nil
    if let tv = textView, let range {
      tv.setSelectedRange(range)
    }
    restoreEditorFocus()
  }

  func restoreEditorFocus() {
    guard let tv = textView else { return }
    if tv.window?.firstResponder !== tv {
      tv.window?.makeFirstResponder(tv)
    }
    refreshToolbarState()
  }

  func refreshToolbarState() {
    guard let tv = textView, let sv = scrollView else {
      showToolbar = false
      return
    }

    isEditorEmpty = tv.string.isEmpty && DraftMarkdown.blockStyle(in: tv.typingAttributes) == .body

    if holdsSelection {
      if let range = savedLinkRange, let rect = selectionRectInScrollView(tv: tv, sv: sv, range: range) {
        selectionRect = rect
        showToolbar = true
      }
      return
    }

    let range = tv.selectedRange()
    guard range.length > 0, let storage = tv.textStorage, NSMaxRange(range) <= storage.length else {
      showToolbar = false
      return
    }

    if range.length == 1, storage.attribute(.attachment, at: range.location, effectiveRange: nil) != nil {
      showToolbar = false
      return
    }
    guard let rect = selectionRectInScrollView(tv: tv, sv: sv, range: range) else {
      showToolbar = false
      return
    }

    // Inspect attributes at the selection start (and detect whether inline traits apply across the whole selection).
    let startAttrs = storage.attributes(at: range.location, effectiveRange: nil)
    blockStyle = DraftMarkdown.blockStyle(in: startAttrs)

    var allBold = true
    var allItalic = true
    var allUnderline = true
    var allStrike = true
    var allCode = true
    var foundLink: String?
    var inspectedAny = false

    storage.enumerateAttributes(in: range, options: []) { attrs, _, _ in
      inspectedAny = true
      let style = DraftMarkdown.inlineStyle(in: attrs)
      if !style.isBold { allBold = false }
      if !style.isItalic { allItalic = false }
      if !style.isUnderline { allUnderline = false }
      if !style.isStrikethrough { allStrike = false }
      if !style.isInlineCode { allCode = false }
      if foundLink == nil, let url = style.linkURL { foundLink = url }
    }

    isBold = inspectedAny && allBold
    isItalic = inspectedAny && allItalic
    isUnderline = inspectedAny && allUnderline
    isStrikethrough = inspectedAny && allStrike
    isInlineCode = inspectedAny && allCode
    linkURL = foundLink
    selectionRect = rect
    showToolbar = true
  }

  private func selectionRectInScrollView(tv: RichDraftTextView, sv: NSScrollView, range: NSRange) -> CGRect? {
    guard let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
    lm.ensureLayout(for: tc)
    let glyphRange = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    guard glyphRange.length > 0 else { return nil }
    var bounding = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
    bounding.origin.x += tv.textContainerOrigin.x
    bounding.origin.y += tv.textContainerOrigin.y

    let inScroll = sv.convert(bounding, from: tv)
    let topY = sv.isFlipped ? inScroll.minY : (sv.bounds.height - inScroll.maxY)
    let bottomY = sv.isFlipped ? inScroll.maxY : (sv.bounds.height - inScroll.minY)
    let normalized = CGRect(x: inScroll.minX, y: topY, width: max(1, inScroll.width), height: max(1, bottomY - topY))

    // Hide when scrolled completely outside the visible viewport.
    let visibleBounds = CGRect(origin: .zero, size: sv.bounds.size)
    guard normalized.intersects(visibleBounds.insetBy(dx: -20, dy: -20)) else { return nil }
    return normalized
  }
}

// MARK: - SwiftUI Wrapper & Floating Inline Toolbar

/// Notion-style rich text editor backed by canonical Markdown storage.
/// Automatically converts typed and pasted Markdown into styled rich text without showing raw syntax,
/// and floats a formatting toolbar directly above any active text selection.
struct RichDraftEditorView: View {
  /// Room for the block handles. The title above lines up with the text.
  static let textInset: CGFloat = 46
  /// Lets the last line scroll clear of the controls floating over the text.
  static let bottomInset: CGFloat = 64

  let draft: ContentDraft
  var actions: DraftEditorActions?
  @Bindable var controller: RichDraftEditorController
  var mediaJobs: [DraftMediaJob] = []
  var researchJobs: [DraftResearchJob] = []
  @GestureState private var drag: CGPoint?
  var placeholder: String = "Write, paste, or type / for blocks or @ for research…"
  var onEditingChanged: (() -> Void)? = nil

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .topLeading) {
        RichDraftTextViewRepresentable(
          draft: draft,
          controller: controller,
          mediaJobs: mediaJobs,
          researchJobs: researchJobs,
          onPasteImages: actions?.onPasteImages,
          video: actions?.video,
          player: actions?.player,
          pasteVideo: actions?.pasteVideo,
          onEditingChanged: onEditingChanged
        )
        .accessibilityLabel("Original text")
        .popover(item: $controller.preview, attachmentAnchor: .rect(.rect(controller.previewRect))) { reference in
          DraftReferencePopover(reference: reference, edit: actions.map { actions in
            { actions.openReference(reference.id) }
          })
        }

        if draft.originalText.isEmpty && controller.isEditorEmpty && mediaJobs.isEmpty && researchJobs.isEmpty {
          Text(placeholder)
            .font(.system(size: 16))
            .foregroundStyle(.tertiary)
            .padding(.top, 2)
            .padding(.leading, Self.textInset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }

        if let menu = controller.commandMenu {
          DraftCommandPicker(controller: controller, menu: menu, size: proxy.size)
        } else if let handle = controller.handle, !controller.showToolbar {
          DraftBlockHandle(controller: controller, handle: handle, drag: $drag)
          if let drag, let target = controller.handleAt(drag), target.block != handle.block {
            let below = target.block.start > handle.block.start
            Capsule().fill(Color.accentColor).frame(height: 2).padding(.horizontal, 42)
              .offset(y: below ? target.bounds.maxY : target.bounds.minY)
              .allowsHitTesting(false)
          }
        }
        if controller.showToolbar && controller.mediaRequest == nil && controller.commandMenu == nil && controller.researchRequest == nil {
          InlineFormattingToolbar(controller: controller, draft: draft, actions: actions, containerSize: proxy.size)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            .zIndex(10)
        }
      }
      .coordinateSpace(name: "draftBlocks")
      .onContinuousHover { phase in
        guard drag == nil else { return }
        switch phase {
        case .active(let point): controller.hover(point)
        case .ended: controller.handle = nil
        }
      }
      .onChange(of: proxy.size) { controller.repositionCommands() }
      .animation(.easeOut(duration: 0.14), value: controller.showToolbar)
      .animation(.easeOut(duration: 0.12), value: controller.isEditingLink)
    }
    .sheet(item: $controller.newReference, onDismiss: { controller.releaseSelection() }) { selection in
      NavigationStack {
        DraftReferenceEditor(reference: DraftReference(), isNew: true, passage: selection.text,
                             onCancel: { controller.newReference = nil }) { reference in
          let saved = actions?.saveReference(reference) ?? draft.saveReference(reference)
          controller.newReference = nil
          controller.link(selection.range, to: saved)
        }
      }
      .frame(minWidth: 460, idealWidth: 500, maxWidth: .infinity, minHeight: 460, idealHeight: 500, maxHeight: .infinity)
    }
  }
}

struct DraftSelection: Identifiable {
  let id = UUID()
  let range: NSRange
  let markdown: String
  let preceding: String
  @MainActor var text: String { DraftMarkdown.plainText(fromMarkdown: DraftImageReference.removingImages(from: markdown)) }
}

/// What the editor asks of the workspace around it. Without these it only formats text.
struct DraftEditorActions {
  typealias Player = @MainActor (DraftVideoSource, @escaping () -> Void) -> NSView
  let ask: @MainActor (DraftSelection, DraftEditAction, String) -> Void
  let saveReference: @MainActor (DraftReference) -> DraftReference
  let openReference: @MainActor (UUID) -> Void
  let onPasteImages: @MainActor ([Data]) -> Void
  let video: @MainActor (UUID) -> MediaAsset?
  let player: Player
  let pasteVideo: @MainActor (URL) -> MediaAsset?
}

private struct InlineFormattingToolbar: View {
  @Bindable var controller: RichDraftEditorController
  let draft: ContentDraft
  let actions: DraftEditorActions?
  let containerSize: CGSize
  @State private var measuredSize: CGSize = CGSize(width: 340, height: 36)
  @FocusState private var linkFieldFocused: Bool

  private var anchorPosition: CGPoint {
    let toolbarWidth = max(180, measuredSize.width)
    let toolbarHeight = max(34, measuredSize.height)
    let padding: CGFloat = 10
    let gap: CGFloat = 10

    let desiredX = controller.selectionRect.midX
    let minX = toolbarWidth / 2 + padding
    let maxX = max(minX, containerSize.width - toolbarWidth / 2 - padding)
    let clampedX = min(max(desiredX, minX), maxX)

    let aboveY = controller.selectionRect.minY - toolbarHeight / 2 - gap
    let belowY = controller.selectionRect.maxY + toolbarHeight / 2 + gap
    let resolvedY: CGFloat
    if aboveY >= toolbarHeight / 2 + 4 {
      resolvedY = aboveY
    } else {
      resolvedY = min(containerSize.height - toolbarHeight / 2 - 4, belowY)
    }
    return CGPoint(x: clampedX, y: max(toolbarHeight / 2 + 4, resolvedY))
  }

  var body: some View {
    Group {
      if controller.isEditingLink {
        linkEditorBar
      } else {
        formattingBar
      }
    }
    .padding(.horizontal, 6)
    .padding(.vertical, 5)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(.separator.opacity(0.7), lineWidth: 0.75)
    )
    .shadow(color: .black.opacity(0.16), radius: 12, x: 0, y: 4)
    .background(
      GeometryReader { geo in
        Color.clear
          .onAppear { measuredSize = geo.size }
          .onChange(of: geo.size) { _, newSize in measuredSize = newSize }
      }
    )
    .position(anchorPosition)
  }

  private var formattingBar: some View {
    VStack(spacing: 4) {
      styleRow
      if let actions {
        Divider()
        actionRow(actions)
      }
    }
    .fixedSize()
  }

  private var styleRow: some View {
    HStack(spacing: 2) {
      Menu {
        ForEach(DraftBlockStyle.allCases) { style in
          Button {
            controller.applyBlockStyle(style)
          } label: {
            if controller.blockStyle == style {
              Label(style.title, systemImage: "checkmark")
            } else {
              Label(style.title, systemImage: style.symbolName)
            }
          }
        }
      } label: {
        Text(controller.blockStyle.shortLabel)
          .font(.system(size: 12, weight: .semibold))
          .padding(.horizontal, 6)
          .frame(height: 26)
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .help("Turn into heading, list, quote, or code block")
      .accessibilityLabel("Block style")

      Divider()
        .frame(height: 16)
        .padding(.horizontal, 3)

      toolbarToggle(active: controller.isBold, help: "Bold (⌘B)", accessibility: "Bold") {
        controller.toggleBold()
      } label: {
        Text("B").font(.system(size: 13, weight: .bold))
      }

      toolbarToggle(active: controller.isItalic, help: "Italic (⌘I)", accessibility: "Italic") {
        controller.toggleItalic()
      } label: {
        Text("I").font(.system(size: 13, weight: .medium).italic())
      }

      toolbarToggle(active: controller.isUnderline, help: "Underline (⌘U)", accessibility: "Underline") {
        controller.toggleUnderline()
      } label: {
        Text("U").font(.system(size: 13, weight: .medium)).underline()
      }

      toolbarToggle(active: controller.isStrikethrough, help: "Strikethrough (⇧⌘X)", accessibility: "Strikethrough") {
        controller.toggleStrikethrough()
      } label: {
        Text("S").font(.system(size: 13, weight: .medium)).strikethrough()
      }

      toolbarToggle(active: controller.isInlineCode, help: "Inline code (⌘E)", accessibility: "Inline code") {
        controller.toggleInlineCode()
      } label: {
        Image(systemName: "chevron.left.forwardslash.chevron.right")
          .font(.system(size: 11, weight: .semibold))
      }

      Divider()
        .frame(height: 16)
        .padding(.horizontal, 3)

      toolbarToggle(active: controller.linkURL != nil, help: "Add or edit link (⌘K)", accessibility: "Link") {
        controller.beginEditingLink()
      } label: {
        Image(systemName: "link")
          .font(.system(size: 12, weight: .medium))
      }

      if controller.isBold || controller.isItalic || controller.isUnderline || controller.isStrikethrough
          || controller.isInlineCode || controller.linkURL != nil || controller.blockStyle != .body {
        toolbarToggle(active: false, help: "Clear formatting", accessibility: "Clear formatting") {
          controller.clearFormatting()
        } label: {
          Image(systemName: "eraser")
            .font(.system(size: 11, weight: .medium))
        }
      }
    }
  }

  private func actionRow(_ actions: DraftEditorActions) -> some View {
    HStack(spacing: 6) {
      toolbarToggle(active: controller.panel == .reference, help: "Link to a reference", accessibility: "Link to reference") {
        controller.open(.reference)
      } label: {
        Image(systemName: "quote.opening")
          .font(.system(size: 11, weight: .semibold))
      }
      .popover(isPresented: shows(.reference), arrowEdge: .bottom) {
        DraftReferencePicker(references: draft.references, linked: controller.linkURL) { reference in
          guard let selection = controller.selection else { return controller.closePanel() }
          controller.closePanel()
          controller.link(selection.range, to: reference)
        } onAdd: {
          controller.newReference = controller.selection
          controller.closePanel()
        }
      }

      Divider()
        .frame(height: 16)
        .padding(.horizontal, 3)

      toolbarToggle(active: false, help: "Generate an image from this selection", accessibility: "Generate image from selection") {
        controller.openMedia(.generate, usingSelection: true)
      } label: {
        Image(systemName: "photo.badge.plus").font(.system(size: 13, weight: .medium))
      }
      toolbarToggle(active: false, help: "Generate a video from this selection", accessibility: "Generate video from selection") {
        // Suggest Motion Video until someone picks another engine.
        controller.openMedia(.generate, video: true, motion: DraftMediaChoices.load().videoEngine == nil, usingSelection: true)
      } label: {
        Image(systemName: "video.badge.plus").font(.system(size: 13, weight: .medium))
      }

      toolbarToggle(active: false, help: "Research and edit selection", accessibility: "Research selection") {
        _ = controller.researchSelection(showMenu: false)
      } label: {
        Image(systemName: "globe").font(.system(size: 13, weight: .medium))
      }
      .disabled(!controller.canResearchSelection)
      Button {
        controller.open(.ask)
      } label: {
        Label("Ask", systemImage: "sparkles")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white)
          .padding(.horizontal, 7)
          .frame(height: 26)
          .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .fill(Color(red: 0.45, green: 0.24, blue: 0.83))
              .brightness(controller.panel == .ask ? -0.1 : 0)
          }
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .fixedSize()
      .help("Ask the assistant to edit this text (⌘J)")
      .accessibilityLabel("Ask the assistant")
      .popover(isPresented: shows(.ask), arrowEdge: .bottom) {
        DraftAskPopover { action, instructions in
          let selection = controller.selection
          controller.closePanel()
          if let selection { actions.ask(selection, action, instructions) }
        }
      }
    }
  }

  private func shows(_ panel: RichDraftEditorController.Panel) -> Binding<Bool> {
    Binding(get: { controller.panel == panel }, set: { if !$0, controller.panel == panel { controller.closePanel() } })
  }

  private var linkEditorBar: some View {
    HStack(spacing: 6) {
      Image(systemName: "link")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.leading, 4)

      TextField("https://example.com", text: $controller.linkDraftURL)
        .textFieldStyle(.plain)
        .font(.system(size: 12.5))
        .frame(width: 210)
        .focused($linkFieldFocused)
        .onSubmit { controller.commitLink() }
        .onExitCommand { controller.cancelLinkEdit() }
        .onAppear { linkFieldFocused = true }

      Button("Apply") {
        controller.commitLink()
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.small)

      if controller.linkURL != nil {
        Button(role: .destructive) {
          controller.removeLink()
        } label: {
          Image(systemName: "trash")
            .font(.system(size: 11))
        }
        .buttonStyle(.borderless)
        .help("Remove link")
      }

      Button {
        controller.cancelLinkEdit()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.borderless)
      .help("Cancel")
    }
    .padding(.horizontal, 4)
  }

  private func toolbarToggle<Label: View>(
    active: Bool,
    help: String,
    accessibility: String,
    action: @escaping () -> Void,
    @ViewBuilder label: () -> Label
  ) -> some View {
    Button(action: action) {
      label()
        .foregroundStyle(active ? Color.accentColor : Color.primary)
        .frame(width: 26, height: 26)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(active ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel(accessibility)
  }
}

// MARK: - NSViewRepresentable Bridge

private struct RichDraftTextViewRepresentable: NSViewRepresentable {
  let draft: ContentDraft
  let controller: RichDraftEditorController
  let mediaJobs: [DraftMediaJob]
  let researchJobs: [DraftResearchJob]
  let onPasteImages: (@MainActor ([Data]) -> Void)?
  let video: (@MainActor (UUID) -> MediaAsset?)?
  let player: DraftEditorActions.Player?
  let pasteVideo: (@MainActor (URL) -> MediaAsset?)?
  let onEditingChanged: (() -> Void)?

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = false
    scrollView.autohidesScrollers = true
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.contentView.postsBoundsChangedNotifications = true
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.contentInsets.bottom = RichDraftEditorView.bottomInset
    scrollView.scrollerInsets.bottom = -RichDraftEditorView.bottomInset

    let textStorage = NSTextStorage()
    let layoutManager = NSLayoutManager()
    textStorage.addLayoutManager(layoutManager)

    let textContainer = NSTextContainer(containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    textContainer.widthTracksTextView = true
    textContainer.lineFragmentPadding = 0
    layoutManager.addTextContainer(textContainer)

    let textView = RichDraftTextView(frame: .zero, textContainer: textContainer)
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.drawsBackground = false
    textView.isRichText = true
    textView.importsGraphics = false
    textView.allowsUndo = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticLinkDetectionEnabled = false
    textView.usesFindBar = true
    textView.textContainerInset = NSSize(width: RichDraftEditorView.textInset, height: 2)
    textView.typingAttributes = DraftMarkdown.attributes(for: .body)
    textView.linkTextAttributes = [
      .foregroundColor: NSColor.controlAccentColor,
      .underlineStyle: NSUnderlineStyle.single.rawValue,
      .cursor: NSCursor.pointingHand,
    ]
    textView.delegate = context.coordinator
    textView.editorController = controller
    textView.onPasteImages = { [weak coordinator = context.coordinator] in coordinator?.parent.onPasteImages?($0) }
    textView.video = { [weak coordinator = context.coordinator] in coordinator?.parent.video?($0) }
    textView.player = player
    textView.pasteVideo = { [weak coordinator = context.coordinator] in coordinator?.parent.pasteVideo?($0) }
    textView.onProgrammaticChange = { [weak coordinator = context.coordinator] in
      coordinator?.syncMarkdownFromEditor()
    }

    scrollView.documentView = textView

    controller.textView = textView
    controller.scrollView = scrollView
    context.coordinator.textView = textView
    context.coordinator.scrollView = scrollView
    context.coordinator.observeScroll(scrollView)
    context.coordinator.loadMarkdown(draft.originalText)

    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    context.coordinator.parent = self
    controller.textView = context.coordinator.textView
    controller.scrollView = scrollView
    context.coordinator.syncFromExternalMarkdownIfNeeded(draft.originalText)
    if let view = controller.textView {
      for job in mediaJobs { job.anchor.attach(view) }
      for job in researchJobs { job.anchor.attach(view) }
      view.showPendingMedia(mediaJobs, research: researchJobs)
    }
  }

  static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
    coordinator.textView?.stopVideo()
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: RichDraftTextViewRepresentable
    weak var textView: RichDraftTextView?
    weak var scrollView: NSScrollView?
    private var imageIDs = Set<String>()
    private var lastSyncedMarkdown: String = ""
    private var imports = CloudSync.shared.imports
    private var isApplyingInternalUpdate = false
    private var boundsObserver: NSObjectProtocol?
    /// Reloading replaces the text an older undo step points into, so the editor owns its history.
    private let undoManager = UndoManager()

    init(parent: RichDraftTextViewRepresentable) {
      self.parent = parent
    }

    isolated deinit {
      if let boundsObserver {
        NotificationCenter.default.removeObserver(boundsObserver)
      }
    }

    func observeScroll(_ scrollView: NSScrollView) {
      boundsObserver = NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification,
        object: scrollView.contentView,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.parent.controller.refreshToolbarState()
          self?.parent.controller.repositionCommands()
        }
      }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      let target = (link as? URL)?.absoluteString ?? link as? String ?? ""
      guard let reference = parent.draft.reference(forLink: target) else {
        // A deleted internal reference must never be passed to another app.
        return target.hasPrefix(DraftReferenceLinks.scheme + ":")
      }
      parent.controller.preview(reference, at: charIndex)
      return true
    }

    func loadMarkdown(_ markdown: String) {
      guard let tv = textView, let storage = tv.textStorage else { return }
      undoManager.removeAllActions()
      parent.controller.revision = UUID()
      parent.controller.researchRequest = nil
      parent.controller.commandMenu = nil
      parent.controller.handle = nil
      isApplyingInternalUpdate = true
      defer { isApplyingInternalUpdate = false }

      let document = DraftEditorDocument(markdown: markdown, images: parent.draft.inlineImages)
      imageIDs = Set(document.images.keys)
      storage.setAttributedString(document.render(video: parent.video))
      tv.typingAttributes = DraftMarkdown.attributes(for: .body)
      tv.needsDisplay = true
      lastSyncedMarkdown = markdown
      parent.controller.isEditorEmpty = tv.string.isEmpty && DraftMarkdown.blockStyle(in: tv.typingAttributes) == .body
      parent.controller.refreshToolbarState()
    }

    /// iCloud can deliver an image after the text that shows it.
    private func imagesArrived() -> Bool {
      guard CloudSync.shared.imports != imports else { return false }
      imports = CloudSync.shared.imports
      return lastSyncedMarkdown.contains("![Image][finetext-") && !Set(parent.draft.inlineImages.keys).isSubset(of: imageIDs)
    }

    func syncFromExternalMarkdownIfNeeded(_ incoming: String) {
      guard !isApplyingInternalUpdate else { return }
      let arrived = imagesArrived()
      guard arrived || incoming != lastSyncedMarkdown else { return }
      loadMarkdown(incoming)
    }

    func syncMarkdownFromEditor() {
      guard !isApplyingInternalUpdate, let tv = textView, let storage = tv.textStorage else { return }
      let document = DraftEditorDocument(storage)
      let serialized = document.markdown
      lastSyncedMarkdown = serialized
      parent.controller.isEditorEmpty = tv.string.isEmpty && DraftMarkdown.blockStyle(in: tv.typingAttributes) == .body
      if parent.draft.originalText != serialized {
        parent.controller.revision = UUID()
        isApplyingInternalUpdate = true
        parent.draft.originalText = serialized
        if imageIDs != Set(document.images.keys) {
          parent.draft.replaceInlineImages(document.images)
          imageIDs = Set(document.images.keys)
        }
        isApplyingInternalUpdate = false
        parent.onEditingChanged?()
      }
      parent.controller.refreshToolbarState()
    }

    func textDidChange(_ notification: Notification) {
      guard !isApplyingInternalUpdate, let tv = textView else { return }
      if !tv.hasMarkedText() {
        tv.applyLiveMarkdownAutoFormat()
      }
      syncMarkdownFromEditor()
      parent.controller.handle = nil
      parent.controller.updateCommands()
      tv.needsDisplay = true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let tv = textView else { return }
      if let menu = parent.controller.commandMenu,
         tv.selectedRange() != menu.expectedSelection {
        parent.controller.commandMenu = nil
      }
      if tv.selectedRange().length == 0 && !parent.controller.isEditingLink {
        tv.syncTypingAttributesForCaret()
      }
      parent.controller.refreshToolbarState()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      guard let tv = textView as? RichDraftTextView else { return false }
      if commandSelector == #selector(NSResponder.insertNewline(_:)) {
        if tv.handleSmartNewline() {
          syncMarkdownFromEditor()
          return true
        }
      } else if commandSelector == #selector(NSResponder.deleteBackward(_:)) {
        if tv.handleSmartBackspace() {
          syncMarkdownFromEditor()
          return true
        }
      } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
        if parent.controller.isEditingLink {
          parent.controller.cancelLinkEdit()
          return true
        }
        if parent.controller.showToolbar {
          parent.controller.showToolbar = false
          return true
        }
      }
      return false
    }
  }
}

/// The file wrapper keeps the original bytes alive for undo after an image is deleted.
struct DraftEditorDocument: Codable {
  static let pasteboardType = NSPasteboard.PasteboardType("app.rxlab.finetext.draft-selection")
  let markdown: String
  let images: [String: Data]

  init(markdown: String, images: [String: Data]) {
    self.markdown = markdown
    self.images = images
  }

  @MainActor init(_ text: NSAttributedString) {
    guard text.containsAttachments else {
      self.init(markdown: DraftMarkdown.markdown(from: text), images: [:])
      return
    }
    let source = NSMutableAttributedString(attributedString: text)
    var images: [String: Data] = [:]
    text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length), options: .reverse) { value, range, _ in
      if let cell = (value as? NSTextAttachment)?.attachmentCell as? DraftVideoCell {
        let marker = String(repeating: DraftVideoReference.marker(cell.id), count: range.length)
        source.replaceCharacters(in: range, with: NSAttributedString(string: marker, attributes: DraftMarkdown.attributes(for: .body)))
        return
      }
      guard let wrapper = (value as? NSTextAttachment)?.fileWrapper,
            let name = wrapper.preferredFilename, let data = wrapper.regularFileContents else { return }
      let id = (name as NSString).deletingPathExtension
      images[id] = data
      let block = DraftMarkdown.blockStyle(in: text.attributes(at: range.location, effectiveRange: nil))
      let marker = String(repeating: DraftImageReference.marker(id), count: range.length)
      source.replaceCharacters(in: range, with: NSAttributedString(string: marker, attributes: DraftMarkdown.attributes(for: block)))
    }
    self.init(markdown: DraftMarkdown.markdown(from: source), images: images)
  }

  @MainActor func render(video: (@MainActor (UUID) -> MediaAsset?)? = nil) -> NSAttributedString {
    let text = DraftMarkdown.attributedString(fromMarkdown: markdown)
    guard !images.isEmpty || markdown.contains("![Video][finetext-") else { return text }
    let string = text.string
    let matches = DraftImageReference.mediaPattern.matches(in: string, range: NSRange(location: 0, length: text.length))
    for match in matches.reversed() {
      let id = (string as NSString).substring(with: match.range(at: 2))
      if (string as NSString).substring(with: match.range(at: 1)) == "Video", let uuid = UUID(uuidString: id) {
        text.replaceCharacters(in: match.range, with: Self.video(id: uuid, asset: video?(uuid)))
        continue
      }
      let block = DraftMarkdown.blockStyle(in: text.attributes(at: match.range.location, effectiveRange: nil))
      if let data = images[id], let image = Self.image(data, id: id, block: block) {
        text.replaceCharacters(in: match.range, with: image)
      }
    }
    return text
  }

  @MainActor static func video(id: UUID, asset: MediaAsset?) -> NSAttributedString {
    let attachment = NSTextAttachment()
    attachment.attachmentCell = DraftVideoCell(id: id, asset: asset)
    let content = NSMutableAttributedString(attachment: attachment)
    content.addAttributes(DraftMarkdown.attributes(for: .body), range: NSRange(location: 0, length: 1))
    return content
  }

  @MainActor static func image(_ data: Data, id: String = UUID().uuidString, block: DraftBlockStyle) -> NSAttributedString? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let type = CGImageSourceGetType(source), let format = UTType(type as String), format.conforms(to: .image),
          let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536,
          ] as CFDictionary) else { return nil }
    let size = NSSize(width: preview.width, height: preview.height)
    let image = NSImage(cgImage: preview, size: size)
    let wrapper = FileWrapper(regularFileWithContents: data)
    wrapper.preferredFilename = id + "." + (format.preferredFilenameExtension ?? "img")
    let attachment = NSTextAttachment(fileWrapper: wrapper)
    attachment.attachmentCell = DraftImageCell(imageCell: image)
    let result = NSMutableAttributedString(attachment: attachment)
    result.addAttributes(DraftMarkdown.attributes(for: block), range: NSRange(location: 0, length: 1))
    return result
  }
}

private class DraftImageCell: NSTextAttachmentCell {
  nonisolated override func cellFrame(
    for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
    glyphPosition position: NSPoint, characterIndex charIndex: Int
  ) -> NSRect {
    let size = (self as NSTextAttachmentCellProtocol).cellSize()
    let style = textContainer.layoutManager?.textStorage?
      .attribute(.paragraphStyle, at: charIndex, effectiveRange: nil) as? NSParagraphStyle
    let indents = (style?.headIndent ?? 0) - min(0, style?.tailIndent ?? 0)
    let width = max(0, lineFrag.width - 2 * textContainer.lineFragmentPadding - indents)
    let height = DraftMediaLayout.image(size).height(for: width)
    return NSRect(x: 0, y: 0, width: width, height: height)
  }

  override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
    guard let image else { return }
    // Keep the whole image visible when the height limit leaves space on either side.
    guard image.size.width > 0, image.size.height > 0 else { return }
    let scale = min(cellFrame.width / image.size.width, cellFrame.height / image.size.height)
    let rect = cellFrame.insetBy(dx: (cellFrame.width - image.size.width * scale) / 2,
                                 dy: (cellFrame.height - image.size.height * scale) / 2)
    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
  }
}

// MARK: - Custom NSTextView (Notion-style Auto-Format, Shortcuts, & Custom Block Decorations)

final class RichDraftTextView: NSTextView, @MainActor NSLayoutManagerDelegate {
  weak var editorController: RichDraftEditorController?
  var onProgrammaticChange: (() -> Void)?
  var onPasteImages: (([Data]) -> Void)?
  var video: (@MainActor (UUID) -> MediaAsset?)?
  var player: DraftEditorActions.Player?
  private var playback: (anchor: DraftMediaAnchor, view: NSView, jobID: UUID?)?
  var pasteVideo: ((URL) -> MediaAsset?)?
  private var isAutoFormatting = false

  // Reserve space in TextKit only. Pending media must never become part of
  // the draft, its undo history, or a selection copied to another app.
  private struct PendingBlock {
    let id: UUID
    let anchor: DraftMediaAnchor
    let view: NSView
    let media: DraftMediaLayout?

    func height(for width: CGFloat) -> CGFloat {
      media?.height(for: width) ?? DraftResearchBlock.height
    }
  }
  private var pendingBlocks: [PendingBlock] = []

  private static let mediaParagraph = DraftMarkdown.paragraphStyle(for: .body)

  private func mediaWidth(in container: NSTextContainer) -> CGFloat {
    max(0, container.containerSize.width - 2 * container.lineFragmentPadding)
  }

  // TextKit adds both line and paragraph spacing to an attachment on its own line.
  private func slotHeight(for job: PendingBlock, in container: NSTextContainer) -> CGFloat {
    job.height(for: mediaWidth(in: container)) + Self.mediaParagraph.lineSpacing + Self.mediaParagraph.paragraphSpacing
  }

  func showPendingMedia(_ jobs: [DraftMediaJob], research: [DraftResearchJob] = []) {
    if let id = playback?.jobID, !jobs.contains(where: { $0.id == id }) { stopVideo() }
    let insertions = jobs.filter { $0.anchor.target == nil }
    guard insertions.map(\.id) + research.map(\.id) != pendingBlocks.map(\.id) else { return }
    let previous = Set(pendingBlocks.map(\.id))
    for block in pendingBlocks { block.view.removeFromSuperview() }
    pendingBlocks = insertions.map { job in
      let view = NSHostingView(rootView: DraftMediaPlaceholder(job: job))
      view.sizingOptions = []
      addSubview(view)
      return PendingBlock(id: job.id, anchor: job.anchor, view: view, media: job.layout)
    }
    for job in research {
      let view = NSHostingView(rootView: DraftResearchBlock(job: job) { [weak self] in
        self?.editorController?.researchActivity = job
      })
      view.sizingOptions = []
      addSubview(view)
      pendingBlocks.append(PendingBlock(id: job.id, anchor: job.anchor, view: view, media: nil))
    }
    layoutManager?.delegate = pendingBlocks.isEmpty ? nil : self
    refreshBlockLayout()
    if let newest = pendingBlocks.last(where: { !previous.contains($0.id) }), !newest.view.isHidden {
      scrollToVisible(newest.view.frame.insetBy(dx: 0, dy: -8))
    }
  }

  // AppKit moves the first line back to the top, which would push media waiting above it out of view.
  override var textContainerOrigin: NSPoint {
    var origin = super.textContainerOrigin
    if pendingBlocks.contains(where: { $0.anchor.location == 0 }) { origin.y = textContainerInset.height }
    return origin
  }

  private func refreshBlockLayout() {
    layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: string.utf16.count),
                                    actualCharacterRange: nil)
    minSize.height = 0
    sizeToFit()
    positionPendingBlocks()
    needsDisplay = true
  }

  func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                     lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                     in textContainer: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
    let range = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    var changed = false
    for block in pendingBlocks {
      guard let index = block.anchor.location else { continue }
      let height = slotHeight(for: block, in: textContainer)
      if index == 0 && range.location == 0 {
        rect.pointee.origin.y += height
        used.pointee.origin.y += height
      } else if index > 0 && NSLocationInRange(index - 1, range) {
        rect.pointee.size.height += height
      } else { continue }
      changed = true
    }
    return changed
  }

  override func layout() {
    super.layout()
    positionPendingBlocks()
    positionPlayer()
  }

  func playVideo(_ asset: MediaAsset, at index: Int) {
    guard mediaTarget(at: index) == .video(asset.id) else { return }
    let anchor = DraftMediaAnchor(editor: self, location: index, target: .video(asset.id))
    play(.saved(asset.localURL(), title: asset.title), anchor: anchor)
  }

  func playPreview(_ job: DraftMediaJob) {
    guard job.preview != nil, job.anchor.editor === self, job.anchor.location != nil else { return }
    if let playback, playback.jobID == job.id {
      scrollToVisible(playback.view.frame)
      return
    }
    play(.live(job), anchor: job.anchor, jobID: job.id)
  }

  private func play(_ source: DraftVideoSource, anchor: DraftMediaAnchor, jobID: UUID? = nil) {
    guard let player else { return }
    stopVideo()
    let view = player(source) { [weak self] in self?.stopVideo() }
    playback = (anchor, view, jobID)
    addSubview(view)
    if anchor.target == nil { positionPendingBlocks() }
    positionPlayer()
    scrollToVisible(view.frame)
  }

  func stopVideo() {
    guard let playback else { return }
    self.playback = nil
    playback.view.removeFromSuperview()
    if playback.anchor.target == nil { positionPendingBlocks() }
  }

  private func positionPlayer() {
    guard let (anchor, view, id) = playback else { return }
    if anchor.target == nil {
      guard anchor.location != nil, let slot = pendingBlocks.first(where: { $0.id == id }) else {
        stopVideo()
        return
      }
      view.frame = slot.view.frame
      return
    }
    guard let index = anchor.location, mediaTarget(at: index) == anchor.target,
          let layout = layoutManager, let container = textContainer else {
      stopVideo()
      return
    }
    let glyph = layout.glyphIndexForCharacter(at: index)
    var frame = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
      .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    frame.size = layout.attachmentSize(forGlyphAt: glyph)
    view.frame = frame
  }

  private func positionPendingBlocks() {
    guard !pendingBlocks.isEmpty, let manager = layoutManager, let container = textContainer else { return }
    manager.ensureLayout(for: container)
    let width = mediaWidth(in: container)
    var nextY: [CGFloat: CGFloat] = [:]
    let origin = textContainerOrigin
    for job in pendingBlocks {
      let view = job.view
      guard let index = job.anchor.location, index <= string.utf16.count else {
        view.isHidden = true
        continue
      }
      view.isHidden = playback?.jobID == job.id
      let top: CGFloat
      if index == 0 {
        top = string.isEmpty ? manager.extraLineFragmentRect.maxY : 0
      } else {
        let glyph = manager.glyphIndexForCharacter(at: index - 1)
        let used = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let style = textStorage?.attribute(.paragraphStyle, at: index - 1, effectiveRange: nil) as? NSParagraphStyle
        let spacing = style ?? Self.mediaParagraph
        top = used.maxY + spacing.paragraphSpacing + (index == string.utf16.count && !string.hasSuffix("\n") ? spacing.lineSpacing : 0)
      }
      let y = nextY[top] ?? top
      view.frame = NSRect(x: origin.x + container.lineFragmentPadding, y: origin.y + y,
                          width: width, height: job.height(for: width))
      nextY[top] = y + slotHeight(for: job, in: container)
    }
    // The last line has no following glyph to extend the scrollable area.
    var bottom = nextY.values.max() ?? 0
    // AppKit measures the text without the space held above its first line.
    if nextY[0] != nil { bottom = max(bottom, manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY) }
    let height = bottom + 2 * origin.y
    if minSize.height != height {
      minSize.height = height
      sizeToFit()
    }
  }

  override func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    if result, let controller = editorController, !controller.holdsSelection {
      controller.commandMenu = nil
      controller.showToolbar = false
    }
    return result
  }

  // MARK: - Keyboard Shortcuts

  func mediaTarget(at index: Int) -> DraftMediaTarget? {
    guard let storage = textStorage, index >= 0, index < storage.length,
          let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment else { return nil }
    if let cell = attachment.attachmentCell as? DraftVideoCell { return .video(cell.id) }
    guard let data = attachment.fileWrapper?.regularFileContents else { return nil }
    return .image(data)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let standard = super.menu(for: event)
    guard isEditable, let layout = layoutManager, let container = textContainer else { return standard }
    let point = convert(event.locationInWindow, from: nil)
    let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
    let glyph = layout.glyphIndex(for: local, in: container)
    guard glyph < layout.numberOfGlyphs,
          layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local),
          let item = refineItem(at: layout.characterIndexForGlyph(at: glyph)) else { return standard }
    let menu = standard?.copy() as? NSMenu ?? NSMenu()
    if !menu.items.isEmpty { menu.insertItem(.separator(), at: 0) }
    menu.insertItem(item, at: 0)
    return menu
  }

  func refineItem(at index: Int) -> NSMenuItem? {
    guard let controller = editorController, let target = mediaTarget(at: index) else { return nil }
    let item = NSMenuItem(title: target.isVideo ? "Refine Video…" : "Refine Image…",
                          action: #selector(refineMedia(_:)), keyEquivalent: "")
    item.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
    item.target = self
    item.representedObject = DraftMediaRequest(source: .generate, video: target.isVideo, motion: false,
                                               prompt: "", location: index, revision: controller.revision, target: target)
    return item
  }

  @objc func refineMedia(_ item: NSMenuItem) {
    guard let request = item.representedObject as? DraftMediaRequest, let controller = editorController,
          controller.revision == request.revision, mediaTarget(at: request.location) == request.target else { return }
    controller.commandMenu = nil
    controller.showToolbar = false
    controller.handle = nil
    controller.mediaRequest = request
  }

  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) { super.mouseDown(with: event); return }
    editorController?.commandMenu = nil
    if let layout = layoutManager, let container = textContainer, let storage = textStorage {
      let point = convert(event.locationInWindow, from: nil)
      let local = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
      let glyph = layout.glyphIndex(for: local, in: container)
      if glyph < layout.numberOfGlyphs,
         let attachment = storage.attribute(.attachment, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? NSTextAttachment,
         let cell = attachment.attachmentCell as? DraftVideoCell,
         layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(local),
         let asset = video?(cell.id), asset.fileExists() {
        playVideo(asset, at: layout.characterIndexForGlyph(at: glyph))
        return
      }
    }
    super.mouseDown(with: event)
  }

  override func keyDown(with event: NSEvent) {
    // Intercept @ before AppKit replaces the passage. Escape keeps the selection intact.
    if event.characters == "@", !event.modifierFlags.contains(.command), !hasMarkedText(),
       isEditable, selectedRange().length > 0, editorController?.researchSelection(showMenu: true) == true {
      return
    }
    if let controller = editorController, let menu = controller.commandMenu, !hasMarkedText(),
       event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
      switch event.keyCode {
      case 125, 126:
        let count = menu.items.count
        controller.commandMenu?.index = (menu.index + (event.keyCode == 125 ? 1 : -1) + count) % count
        return
      case 36, 76, 48:
        controller.choose(menu.items[menu.index])
        return
      case 53:
        controller.commandMenu = nil
        return
      default: break
      }
    }
    super.keyDown(with: event)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, window?.firstResponder === self else {
      return super.performKeyEquivalent(with: event)
    }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

    if flags == .command {
      switch key {
      case "b":
        toggleInlineStyle(\.isBold)
        return true
      case "i":
        toggleInlineStyle(\.isItalic)
        return true
      case "u":
        toggleInlineStyle(\.isUnderline)
        return true
      case "e":
        toggleInlineStyle(\.isInlineCode)
        return true
      case "k":
        if selectedRange().length > 0 {
          editorController?.beginEditingLink()
          return true
        }
      case "j":
        if selectedRange().length > 0 {
          editorController?.open(.ask)
          return true
        }
      default:
        break
      }
    } else if flags == [.command, .shift] && key == "x" {
      toggleInlineStyle(\.isStrikethrough)
      return true
    } else if flags == [.command, .option] {
      switch key {
      case "0": applyBlockStyle(.body); return true
      case "1": applyBlockStyle(.heading1); return true
      case "2": applyBlockStyle(.heading2); return true
      case "3": applyBlockStyle(.heading3); return true
      default: break
      }
    }

    return super.performKeyEquivalent(with: event)
  }

  // MARK: - Clipboard

  private static let imageTypes: [NSPasteboard.PasteboardType] = [
    .init(UTType.gif.identifier), .png, .init(UTType.jpeg.identifier), .tiff, .init(UTType.heic.identifier),
  ]

  override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
    [DraftEditorDocument.pasteboardType] + Self.imageTypes + [.fileURL] + super.readablePasteboardTypes
  }

  override func paste(_ sender: Any?) {
    if !pasteContents(of: .general) { super.paste(sender) }
  }

  @discardableResult
  func pasteContents(of board: NSPasteboard) -> Bool {
    let block = currentCaretBlockStyle()
    let content: NSAttributedString
    if let data = board.data(forType: DraftEditorDocument.pasteboardType),
       let document = try? PropertyListDecoder().decode(DraftEditorDocument.self, from: data) {
      content = document.render(video: video)
      if content.length == 1, content.containsAttachments, selectedRange().length == 0 {
        if insertMediaBlock(content, at: selectedRange().location), !document.images.isEmpty {
          onPasteImages?(Array(document.images.values))
        }
        return true
      }
    } else if let pasteVideo, let url = board.readObjects(forClasses: [NSURL.self], options: [
      .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.movie.identifier]
    ])?.first as? URL, url.isFileURL {
      if let asset = pasteVideo(url) {
        insertMediaBlock(DraftEditorDocument.video(id: asset.id, asset: asset), at: NSMaxRange(selectedRange()))
      }
      return true
    } else if let image = pastedImage(from: board, block: selectedRange().length == 0 ? .body : block) {
      if selectedRange().length == 0 {
        if insertMediaBlock(image, at: selectedRange().location) {
          onPasteImages?(Array(DraftEditorDocument(image).images.values))
        }
        return true
      }
      content = image
    } else if let raw = board.string(forType: .string) {
      content = DraftMarkdown.containsMarkdownSyntax(raw)
        ? DraftMarkdown.attributedString(fromMarkdown: raw)
        : NSAttributedString(string: raw, attributes: DraftMarkdown.attributes(for: block))
    } else {
      return false
    }
    let range = selectedRange()
    guard isEditable, shouldChangeText(in: range, replacementString: content.string) else { return true }
    textStorage?.replaceCharacters(in: range, with: content)
    setSelectedRange(NSRange(location: range.location + content.length, length: 0))
    didChangeText()
    syncTypingAttributesForCaret()
    scrollRangeToVisible(selectedRange())
    if content.containsAttachments {
      let images = DraftEditorDocument(content).images
      if !images.isEmpty { onPasteImages?(Array(images.values)) }
    }
    return true
  }

  private func pastedImage(from board: NSPasteboard, block: DraftBlockStyle) -> NSAttributedString? {
    for type in Self.imageTypes {
      if let data = board.data(forType: type), let image = DraftEditorDocument.image(data, block: block) {
        return image
      }
    }
    let options: [NSPasteboard.ReadingOptionKey: Any] = [
      .urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier],
    ]
    guard let url = board.readObjects(forClasses: [NSURL.self], options: options)?.first as? URL,
          url.isFileURL, let data = try? Data(contentsOf: url) else { return nil }
    return DraftEditorDocument.image(data, block: block)
  }

  override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
    let range = selectedRange()
    guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length else {
      return super.writeSelection(to: pboard, types: types)
    }
    let slice = storage.attributedSubstring(from: range)
    let document = DraftEditorDocument(slice)
    if slice.length == 1, let image = document.images.values.first {
      return MediaClipboard.copyImageData(image, to: pboard)
    }
    pboard.clearContents()
    if slice.containsAttachments, let data = try? PropertyListEncoder().encode(document) {
      pboard.setData(data, forType: DraftEditorDocument.pasteboardType)
    }
    pboard.setString(DraftImageReference.removingImages(from: document.markdown), forType: .string)
    let type: NSAttributedString.DocumentType = document.images.isEmpty ? .rtf : .rtfd
    if let rich = try? slice.data(from: NSRange(location: 0, length: slice.length), documentAttributes: [.documentType: type]) {
      pboard.setData(rich, forType: document.images.isEmpty ? .rtf : .rtfd)
    }
    return true
  }

  // MARK: - Formatting Actions (Toolbar & Shortcuts)

  func applyBlockStyle(_ newBlock: DraftBlockStyle) {
    guard let storage = textStorage else { return }
    let sel = selectedRange()
    let nsString = storage.string as NSString

    if storage.length == 0 {
      typingAttributes = DraftMarkdown.attributes(for: newBlock)
      editorController?.blockStyle = newBlock
      needsDisplay = true
      return
    }

    let safeRange = NSRange(
      location: min(sel.location, nsString.length),
      length: min(sel.length, max(0, nsString.length - min(sel.location, nsString.length)))
    )
    let paragraphRange = nsString.paragraphRange(for: safeRange)

    guard shouldChangeText(in: paragraphRange, replacementString: nil) else { return }

    storage.beginEditing()
    if paragraphRange.length > 0 {
      storage.enumerateAttributes(in: paragraphRange, options: []) { attrs, subRange, _ in
        var inline = DraftMarkdown.inlineStyle(in: attrs)
        if newBlock == .codeBlock {
          inline = DraftMarkdown.InlineStyle()
        }
        var updated = DraftMarkdown.attributes(for: newBlock, style: inline)
        updated[.attachment] = attrs[.attachment]
        storage.setAttributes(updated, range: subRange)
      }
    }
    storage.endEditing()
    typingAttributes = DraftMarkdown.attributes(for: newBlock)
    didChangeText()
    setSelectedRange(sel)
    needsDisplay = true
    onProgrammaticChange?()
  }

  func toggleInlineStyle(_ keyPath: WritableKeyPath<DraftMarkdown.InlineStyle, Bool>) {
    guard let storage = textStorage else { return }
    let range = selectedRange()

    if range.length == 0 {
      var style = DraftMarkdown.inlineStyle(in: typingAttributes)
      style[keyPath: keyPath].toggle()
      let block = currentCaretBlockStyle()
      typingAttributes = DraftMarkdown.attributes(for: block, style: style)
      return
    }

    guard NSMaxRange(range) <= storage.length else { return }

    // Turn off only if the entire selection already has the trait enabled.
    var allEnabled = true
    storage.enumerateAttributes(in: range, options: []) { attrs, _, _ in
      if !DraftMarkdown.inlineStyle(in: attrs)[keyPath: keyPath] {
        allEnabled = false
      }
    }
    let targetValue = !allEnabled

    guard shouldChangeText(in: range, replacementString: nil) else { return }
    storage.beginEditing()
    storage.enumerateAttributes(in: range, options: []) { attrs, subRange, _ in
      guard attrs[.attachment] == nil else { return }
      let block = DraftMarkdown.blockStyle(in: attrs)
      var inline = DraftMarkdown.inlineStyle(in: attrs)
      inline[keyPath: keyPath] = targetValue
      storage.setAttributes(DraftMarkdown.attributes(for: block, style: inline), range: subRange)
    }
    storage.endEditing()
    didChangeText()
    setSelectedRange(range)
    needsDisplay = true
    onProgrammaticChange?()
  }

  func applyLink(_ url: String?, in range: NSRange) {
    guard let storage = textStorage, range.length > 0, NSMaxRange(range) <= storage.length else { return }
    guard shouldChangeText(in: range, replacementString: nil) else { return }

    storage.beginEditing()
    storage.enumerateAttributes(in: range, options: []) { attrs, subRange, _ in
      guard attrs[.attachment] == nil else { return }
      let block = DraftMarkdown.blockStyle(in: attrs)
      var inline = DraftMarkdown.inlineStyle(in: attrs)
      inline.linkURL = url
      storage.setAttributes(DraftMarkdown.attributes(for: block, style: inline), range: subRange)
    }
    storage.endEditing()
    didChangeText()
    setSelectedRange(range)
    needsDisplay = true
    onProgrammaticChange?()
  }

  func clearSelectionFormatting() {
    guard let storage = textStorage else { return }
    let range = selectedRange()
    guard range.length > 0, NSMaxRange(range) <= storage.length else { return }
    guard shouldChangeText(in: range, replacementString: nil) else { return }

    storage.beginEditing()
    let nsString = storage.string as NSString
    let paragraphRange = nsString.paragraphRange(for: range)
    // Reset inline attributes in selection; if whole paragraph is selected, reset block to body too.
    let resetBlock = (range.location == paragraphRange.location && NSMaxRange(range) >= NSMaxRange(paragraphRange) - 1)
    storage.enumerateAttributes(in: range, options: []) { attrs, subRange, _ in
      let block = resetBlock ? .body : DraftMarkdown.blockStyle(in: attrs)
      var updated = DraftMarkdown.attributes(for: block)
      updated[.attachment] = attrs[.attachment]
      storage.setAttributes(updated, range: subRange)
    }
    storage.endEditing()
    didChangeText()
    setSelectedRange(range)
    needsDisplay = true
    onProgrammaticChange?()
  }

  func syncTypingAttributesForCaret() {
    guard let storage = textStorage else { return }
    let loc = selectedRange().location
    let block = currentCaretBlockStyle()
    if storage.length == 0 {
      typingAttributes = DraftMarkdown.attributes(for: block)
      return
    }
    let nsString = storage.string as NSString
    let lineRange = nsString.lineRange(for: NSRange(location: min(loc, nsString.length), length: 0))
    if loc == lineRange.location {
      typingAttributes = DraftMarkdown.attributes(for: block)
      return
    }
    let probe = max(0, min(loc - 1, storage.length - 1))
    let attrs = storage.attributes(at: probe, effectiveRange: nil)
    var inline = DraftMarkdown.inlineStyle(in: attrs)
    // Don't extend links or inline code automatically when moving/typing after them.
    if inline.linkURL != nil || inline.isInlineCode {
      inline.linkURL = nil
      inline.isInlineCode = false
    }
    typingAttributes = DraftMarkdown.attributes(for: block, style: inline)
  }

  private func currentCaretBlockStyle() -> DraftBlockStyle {
    guard let storage = textStorage, storage.length > 0 else {
      return DraftMarkdown.blockStyle(in: typingAttributes)
    }
    let nsString = storage.string as NSString
    let loc = min(selectedRange().location, nsString.length)
    let lineRange = nsString.lineRange(for: NSRange(location: loc, length: 0))
    if lineRange.length > 0 && lineRange.location < storage.length {
      return DraftMarkdown.blockStyle(in: storage.attributes(at: lineRange.location, effectiveRange: nil))
    }
    if loc == nsString.length && nsString.length > 0 && nsString.character(at: nsString.length - 1) == 0x0A {
      return DraftMarkdown.blockStyle(in: typingAttributes)
    }
    let idx = min(loc, storage.length - 1)
    return DraftMarkdown.blockStyle(in: storage.attributes(at: idx, effectiveRange: nil))
  }

  // MARK: - Smart Return & Backspace

  func handleSmartNewline() -> Bool {
    guard let storage = textStorage else { return false }
    let sel = selectedRange()
    guard sel.length == 0 else { return false }
    let nsString = storage.string as NSString
    let lineRange = nsString.lineRange(for: NSRange(location: min(sel.location, nsString.length), length: 0))
    let lineText = nsString.substring(with: lineRange).trimmingCharacters(in: .newlines)
    let currentBlock = currentCaretBlockStyle()

    // Typing ``` + Return turns the line into a code block without keeping ```.
    if currentBlock == .body && lineText.trimmingCharacters(in: .whitespaces) == "```" {
      let replaceRange = NSRange(location: lineRange.location, length: sel.location - lineRange.location)
      if shouldChangeText(in: replaceRange, replacementString: "") {
        storage.replaceCharacters(in: replaceRange, with: "")
        setSelectedRange(NSRange(location: lineRange.location, length: 0))
        typingAttributes = DraftMarkdown.attributes(for: .codeBlock)
        didChangeText()
        needsDisplay = true
      }
      return true
    }

    // Pressing Return on an empty list item, blockquote, or code block exits back to body text.
    if (currentBlock.isList || currentBlock == .blockquote || currentBlock == .codeBlock)
        && lineText.isEmpty {
      if lineRange.length > 0 && lineRange.location < storage.length {
        storage.setAttributes(DraftMarkdown.attributes(for: .body), range: NSRange(location: lineRange.location, length: lineRange.length))
      }
      typingAttributes = DraftMarkdown.attributes(for: .body)
      needsDisplay = true
      return true
    }

    // Pressing Return at the end of a heading starts the next paragraph in normal body style.
    if currentBlock.isHeading {
      let nextBlock: DraftBlockStyle = .body
      let newlineAttrs = DraftMarkdown.attributes(for: nextBlock)
      if shouldChangeText(in: sel, replacementString: "\n") {
        storage.replaceCharacters(in: sel, with: NSAttributedString(string: "\n", attributes: DraftMarkdown.attributes(for: currentBlock)))
        setSelectedRange(NSRange(location: sel.location + 1, length: 0))
        typingAttributes = newlineAttrs
        didChangeText()
        needsDisplay = true
      }
      return true
    }

    // Continuing a list, quote, or code block preserves the block style on the new line.
    if currentBlock.isList || currentBlock == .blockquote || currentBlock == .codeBlock {
      let attrs = DraftMarkdown.attributes(for: currentBlock)
      if shouldChangeText(in: sel, replacementString: "\n") {
        storage.replaceCharacters(in: sel, with: NSAttributedString(string: "\n", attributes: attrs))
        setSelectedRange(NSRange(location: sel.location + 1, length: 0))
        typingAttributes = attrs
        didChangeText()
        needsDisplay = true
      }
      return true
    }

    return false
  }

  func handleSmartBackspace() -> Bool {
    guard let storage = textStorage else { return false }
    let sel = selectedRange()
    guard sel.length == 0 else { return false }

    let currentBlock = currentCaretBlockStyle()
    guard currentBlock != .body else { return false }

    let nsString = storage.string as NSString
    let lineRange = nsString.lineRange(for: NSRange(location: min(sel.location, nsString.length), length: 0))

    // Backspace at the very start of a formatted block resets it to plain Body text (Notion behavior).
    if sel.location == lineRange.location {
      applyBlockStyle(.body)
      return true
    }
    return false
  }

  // MARK: - Live Notion-Style Markdown Auto-Formatting

  func applyLiveMarkdownAutoFormat() {
    guard !isAutoFormatting, let storage = textStorage else { return }
    let sel = selectedRange()
    guard sel.length == 0, sel.location <= storage.length else { return }

    isAutoFormatting = true
    defer { isAutoFormatting = false }

    if tryAutoFormatBlockTrigger(in: storage, caret: sel.location) {
      return
    }
    _ = tryAutoFormatInlineTrigger(in: storage, caret: sel.location)
  }

  private func tryAutoFormatBlockTrigger(in storage: NSTextStorage, caret: Int) -> Bool {
    let nsString = storage.string as NSString
    let lineRange = nsString.lineRange(for: NSRange(location: min(caret, nsString.length), length: 0))
    let currentBlock = currentCaretBlockStyle()
    guard currentBlock == .body else { return false }

    let prefixLength = caret - lineRange.location
    guard prefixLength >= 2 && prefixLength <= 8 else { return false }
    let prefix = nsString.substring(with: NSRange(location: lineRange.location, length: prefixLength))
    guard prefix.hasSuffix(" ") else { return false }

    guard let newBlock = DraftMarkdown.blockTrigger(prefix) else { return false }

    let triggerRange = NSRange(location: lineRange.location, length: prefixLength)
    guard shouldChangeText(in: triggerRange, replacementString: "") else { return false }

    storage.beginEditing()
    storage.deleteCharacters(in: triggerRange)
    let updatedString = storage.string as NSString
    let newLineRange = updatedString.lineRange(for: NSRange(location: min(lineRange.location, updatedString.length), length: 0))
    if newLineRange.length > 0 {
      storage.enumerateAttributes(in: newLineRange, options: []) { attrs, subRange, _ in
        let inline = newBlock == .codeBlock ? DraftMarkdown.InlineStyle() : DraftMarkdown.inlineStyle(in: attrs)
        var updated = DraftMarkdown.attributes(for: newBlock, style: inline)
        updated[.attachment] = attrs[.attachment]
        storage.setAttributes(updated, range: subRange)
      }
    }
    storage.endEditing()

    setSelectedRange(NSRange(location: lineRange.location, length: 0))
    typingAttributes = DraftMarkdown.attributes(for: newBlock)
    didChangeText()
    needsDisplay = true
    return true
  }

  private func tryAutoFormatInlineTrigger(in storage: NSTextStorage, caret: Int) -> Bool {
    let currentBlock = currentCaretBlockStyle()
    guard currentBlock != .codeBlock else { return false }

    let nsString = storage.string as NSString
    let lineRange = nsString.lineRange(for: NSRange(location: min(caret, nsString.length), length: 0))
    let prefixLength = caret - lineRange.location
    guard prefixLength >= 3 else { return false }

    let prefix = nsString.substring(with: NSRange(location: lineRange.location, length: prefixLength))
    guard let match = DraftMarkdown.inlineTrigger(prefix), !match.text.contains("\u{FFFC}") else { return false }

    let replaceRange = NSRange(location: caret - match.length, length: match.length)
    guard replaceRange.location >= lineRange.location, NSMaxRange(replaceRange) <= storage.length else { return false }

    let replacement = NSAttributedString(
      string: match.text,
      attributes: DraftMarkdown.attributes(for: currentBlock, style: match.style)
    )

    guard shouldChangeText(in: replaceRange, replacementString: match.text) else { return false }
    storage.replaceCharacters(in: replaceRange, with: replacement)
    let newCaret = replaceRange.location + replacement.length
    setSelectedRange(NSRange(location: newCaret, length: 0))
    // Reset typing attributes so subsequent typing returns to normal text immediately.
    typingAttributes = DraftMarkdown.attributes(for: currentBlock)
    didChangeText()
    needsDisplay = true
    return true
  }

  // MARK: - Custom Block Decorations (Bullets, Auto-Numbers, Quote Bar, Code Block Box)

  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    guard let storage = textStorage, let lm = layoutManager, let tc = textContainer else { return }

    let origin = textContainerOrigin
    let nsString = storage.string as NSString

    if nsString.length == 0 {
      // Draw block indicator even on an empty first line (e.g., right after typing "- " or "> ").
      let block = DraftMarkdown.blockStyle(in: typingAttributes)
      if block != .body {
        let extraRect = lm.extraLineFragmentRect
        let lineRect = extraRect.height > 0
          ? extraRect.offsetBy(dx: origin.x, dy: origin.y)
          : NSRect(x: origin.x, y: origin.y, width: max(100, bounds.width - origin.x * 2), height: 22)
        drawBlockDecoration(block: block, lineRect: lineRect, blockRect: lineRect, listIndex: 1)
      }
      return
    }

    var cursor = 0
    var numberedCounter = 0
    var codeGroupStartRect: NSRect?
    var codeGroupUnionRect: NSRect?

    func flushCodeBlockBox() {
      if let box = codeGroupUnionRect {
        let padded = NSRect(
          x: origin.x,
          y: box.minY - 3,
          width: max(40, tc.containerSize.width),
          height: box.height + 6
        )
        let path = NSBezierPath(roundedRect: padded, xRadius: 7, yRadius: 7)
        NSColor.labelColor.withAlphaComponent(0.055).setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
        path.lineWidth = 0.75
        path.stroke()
      }
      codeGroupStartRect = nil
      codeGroupUnionRect = nil
    }

    while cursor < nsString.length {
      let lineRange = nsString.lineRange(for: NSRange(location: cursor, length: 0))
      let block = DraftMarkdown.blockStyle(in: storage.attributes(at: lineRange.location, effectiveRange: nil))

      if block == .numberedList {
        numberedCounter += 1
      } else {
        numberedCounter = 0
      }

      let glyphRange = lm.glyphRange(forCharacterRange: lineRange, actualCharacterRange: nil)
      if glyphRange.length > 0 {
        let firstLineRect = lm.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
          .offsetBy(dx: origin.x, dy: origin.y)
        let fullParaRect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
          .offsetBy(dx: origin.x, dy: origin.y)

        if block == .codeBlock {
          if codeGroupStartRect == nil {
            codeGroupStartRect = firstLineRect
            codeGroupUnionRect = fullParaRect
          } else {
            codeGroupUnionRect = codeGroupUnionRect?.union(fullParaRect)
          }
        } else {
          flushCodeBlockBox()
          if fullParaRect.intersects(rect.insetBy(dx: -40, dy: -40)) {
            drawBlockDecoration(block: block, lineRect: firstLineRect, blockRect: fullParaRect, listIndex: numberedCounter)
          }
        }
      }

      let next = NSMaxRange(lineRange)
      if next <= cursor { break }
      cursor = next
    }

    // Handle trailing empty line after final newline (e.g., pressing Return inside a bullet list).
    if nsString.length > 0 && nsString.character(at: nsString.length - 1) == 0x0A {
      let trailingBlock = DraftMarkdown.blockStyle(in: typingAttributes)
      let extraRect = lm.extraLineFragmentRect
      if extraRect.height > 0 {
        let lineRect = extraRect.offsetBy(dx: origin.x, dy: origin.y)
        if trailingBlock == .codeBlock {
          codeGroupUnionRect = codeGroupUnionRect?.union(lineRect) ?? lineRect
        } else {
          flushCodeBlockBox()
          let idx = trailingBlock == .numberedList ? numberedCounter + 1 : 1
          drawBlockDecoration(block: trailingBlock, lineRect: lineRect, blockRect: lineRect, listIndex: idx)
        }
      }
    }

    flushCodeBlockBox()
  }

  private func drawBlockDecoration(block: DraftBlockStyle, lineRect: NSRect, blockRect: NSRect, listIndex: Int) {
    let originX = textContainerOrigin.x
    switch block {
    case .bulletList:
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
        .foregroundColor: NSColor.secondaryLabelColor,
      ]
      let bullet = "•" as NSString
      bullet.draw(at: NSPoint(x: originX + 7, y: lineRect.minY - 0.5), withAttributes: attrs)

    case .numberedList:
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 14.5, weight: .medium),
        .foregroundColor: NSColor.secondaryLabelColor,
      ]
      let label = "\(listIndex)." as NSString
      let size = label.size(withAttributes: attrs)
      label.draw(at: NSPoint(x: originX + max(2, 22 - size.width), y: lineRect.minY + 1), withAttributes: attrs)

    case .blockquote:
      let barRect = NSRect(x: originX + 5, y: blockRect.minY + 1, width: 3, height: max(18, blockRect.height - 6))
      let barPath = NSBezierPath(roundedRect: barRect, xRadius: 1.5, yRadius: 1.5)
      NSColor.controlAccentColor.withAlphaComponent(0.55).setFill()
      barPath.fill()

    case .codeBlock:
      let padded = NSRect(x: originX, y: blockRect.minY - 3, width: max(40, textContainer?.containerSize.width ?? bounds.width), height: blockRect.height + 6)
      let path = NSBezierPath(roundedRect: padded, xRadius: 7, yRadius: 7)
      NSColor.labelColor.withAlphaComponent(0.055).setFill()
      path.fill()

    case .body, .heading1, .heading2, .heading3:
      break
    }
  }
}

private final class DraftVideoCell: DraftImageCell {
  let id: UUID
  private let url: URL?
  private let videoTitle: String
  private var loading = false

  init(id: UUID, asset: MediaAsset?) {
    self.id = id
    url = asset?.localURL()
    videoTitle = asset?.title ?? "Video"
    super.init(imageCell: NSImage(size: NSSize(width: 640, height: 360)))
  }

  required init(coder: NSCoder) {
    id = (coder.decodeObject(of: NSUUID.self, forKey: "draftVideo") as UUID?) ?? UUID()
    url = nil
    videoTitle = "Video"
    super.init(coder: coder)
  }

  override func encode(with coder: NSCoder) {
    super.encode(with: coder)
    coder.encode(id as NSUUID, forKey: "draftVideo")
  }

  nonisolated override func cellFrame(
    for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
    glyphPosition position: NSPoint, characterIndex charIndex: Int
  ) -> NSRect {
    var frame = super.cellFrame(for: textContainer, proposedLineFragment: lineFrag,
                                glyphPosition: position, characterIndex: charIndex)
    frame.size.height = DraftMediaLayout.video.height(for: frame.width)
    return frame
  }

  override func draw(withFrame frame: NSRect, in controlView: NSView?) {
    let available = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    if available, !loading, let url {
      loading = true
      Task { @MainActor [weak self, weak controlView] in
        if let poster = await MediaVideoPoster.load(url)?.image {
          self?.image = NSImage(cgImage: poster, size: NSSize(width: poster.width, height: poster.height))
          controlView?.needsDisplay = true
        }
      }
    }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let radius = DraftVideoCard.radius
    let card = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
    NSColor.controlBackgroundColor.setFill()
    card.fill()
    NSColor.separatorColor.setStroke()
    card.stroke()
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let title = available ? videoTitle : "Video unavailable on this Mac"
    let symbol = NSImage(systemSymbolName: "film", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(hierarchicalColor: .controlAccentColor))
    symbol?.draw(in: NSRect(x: frame.minX + 14, y: frame.minY + 12, width: 16, height: 14),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    (title as NSString).draw(in: NSRect(x: frame.minX + 38, y: frame.minY + 11,
                                        width: max(0, frame.width - 52), height: 18),
      withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                       .foregroundColor: NSColor.labelColor, .paragraphStyle: style])

    let inset = DraftVideoCard.inset
    let media = NSRect(x: frame.minX + inset, y: frame.minY + DraftVideoCard.header,
                       width: frame.width - 2 * inset, height: frame.height - DraftVideoCard.header - inset)
    guard media.width > 0, media.height > 0 else { return }
    NSBezierPath(roundedRect: media, xRadius: DraftVideoCard.mediaRadius, yRadius: DraftVideoCard.mediaRadius).addClip()
    NSColor.black.setFill()
    media.fill()
    guard available else { return }
    super.draw(withFrame: media, in: controlView)
    let center = NSPoint(x: media.midX, y: media.midY)
    NSColor.black.withAlphaComponent(0.6).setFill()
    NSBezierPath(ovalIn: CGRect(x: center.x - 25, y: center.y - 25, width: 50, height: 50)).fill()
    NSColor.white.setFill()
    let play = NSBezierPath()
    play.move(to: NSPoint(x: center.x - 6, y: center.y - 10))
    play.line(to: NSPoint(x: center.x + 10, y: center.y))
    play.line(to: NSPoint(x: center.x - 6, y: center.y + 10))
    play.close()
    play.fill()
  }
}
