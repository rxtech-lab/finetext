import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct DraftSelection: Identifiable {
  let id = UUID()
  let range: NSRange
  let markdown: String
  let preceding: String
  @MainActor var text: String { DraftMarkdown.plainText(fromMarkdown: DraftImageReference.removingImages(from: markdown)) }
}

/// Formatting state and commands for the toolbar, the keyboard shortcuts and the edit menu.
@MainActor @Observable final class DraftEditorController {
  enum Request: Identifiable {
    case link(DraftSelection, current: String?)
    case ask(DraftSelection)
    case reference(DraftSelection)
    var id: UUID {
      switch self {
      case .link(let selection, _), .ask(let selection), .reference(let selection): selection.id
      }
    }
  }

  fileprivate(set) var block = DraftBlockStyle.body
  fileprivate(set) var style = DraftMarkdown.InlineStyle()
  fileprivate(set) var isEditing = false
  fileprivate(set) var isEmpty = true
  fileprivate(set) var canUndo = false
  fileprivate(set) var canRedo = false
  /// Sheets work on the passage that was selected when they opened.
  var request: Request?
  var preview: DraftReference?
  var previewRect: CGRect = .zero
  @ObservationIgnored fileprivate(set) weak var textView: DraftTextView?

  func apply(_ block: DraftBlockStyle) { run { $0.applyBlock(self.block == block ? .body : block) } }
  func toggle(_ trait: WritableKeyPath<DraftMarkdown.InlineStyle, Bool>) { run { $0.toggle(trait) } }
  func clearFormatting() { run { $0.clearFormatting() } }
  func undo() { run { $0.undoManager?.undo() } }
  func redo() { run { $0.undoManager?.redo() } }
  func insertImage(_ data: Data) -> Bool { textView?.insertImage(data) ?? false }
  func link(_ range: NSRange, to target: String?) { run { $0.applyLink(target, in: range) } }
  func beginEditing() { textView?.becomeFirstResponder() }
  func endEditing() { textView?.resignFirstResponder() }

  /// Without a selection, links use the word at the caret and Ask uses its paragraph.
  func openLink() { open { .link($0, current: self.style.linkURL) } }
  func openReference() { open { .reference($0) } }
  func openAsk() { open(.paragraph) { .ask($0) } }

  private func open(_ unit: DraftTextView.Unit = .word, _ make: (DraftSelection) -> Request) {
    guard let selection = textView?.passage(unit) else { return Haptics.failure() }
    Haptics.tap()
    request = make(selection)
  }

  private func run(_ action: (DraftTextView) -> Void) {
    guard let textView else { return }
    Haptics.select()
    action(textView)
    refresh()
  }

  fileprivate func refresh() {
    guard let textView else { return }
    let current = textView.currentFormat
    if block != current.block { block = current.block }
    if style != current.style { style = current.style }
    if isEmpty != textView.text.isEmpty { isEmpty = textView.text.isEmpty }
    if isEditing != textView.isFirstResponder { isEditing = textView.isFirstResponder }
    let undo = textView.undoManager
    if canUndo != (undo?.canUndo ?? false) { canUndo.toggle() }
    if canRedo != (undo?.canRedo ?? false) { canRedo.toggle() }
  }
}

/// Rich text backed by the draft's Markdown. The header scrolls with the text.
struct DraftTextEditor<Header: View>: UIViewRepresentable {
  let draft: ContentDraft
  let controller: DraftEditorController
  let onEdit: () -> Void
  @ViewBuilder let header: () -> Header
  @Environment(\.dynamicTypeSize) private var typeSize

  func makeCoordinator() -> Coordinator { Coordinator(draft: draft, controller: controller, onEdit: onEdit) }

  func makeUIView(context: Context) -> DraftTextView {
    let view = DraftTextView()
    view.delegate = context.coordinator
    view.controller = controller
    let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.showCitation(_:)))
    tap.delegate = context.coordinator
    view.addGestureRecognizer(tap)
    view.onChange = { [weak coordinator = context.coordinator] in coordinator?.publish() }
    controller.textView = view
    context.coordinator.textView = view
    context.coordinator.load(draft.originalText)
    return view
  }

  func updateUIView(_ view: DraftTextView, context: Context) {
    let coordinator = context.coordinator
    coordinator.onEdit = onEdit
    view.setHeader(header())
    if coordinator.typeSize != typeSize || draft.originalText != coordinator.markdown || coordinator.imagesArrived(CloudSync.shared.imports) {
      coordinator.typeSize = typeSize
      coordinator.load(draft.originalText)
    }
  }

  @MainActor final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
    let draft: ContentDraft
    let controller: DraftEditorController
    var onEdit: () -> Void
    weak var textView: DraftTextView?
    var typeSize: DynamicTypeSize?
    private(set) var markdown = ""
    private var imageIDs = Set<String>()
    private var imports = CloudSync.shared.imports

    init(draft: ContentDraft, controller: DraftEditorController, onEdit: @escaping () -> Void) {
      self.draft = draft
      self.controller = controller
      self.onEdit = onEdit
    }

    /// The text changed outside the editor: another version, an assistant edit or a new text size.
    func load(_ source: String) {
      guard let textView else { return }
      let document = DraftEditorDocument(markdown: source, images: source.contains("![Image][finetext-") ? draft.inlineImages : [:])
      markdown = source
      imageIDs = Set(document.images.keys)
      textView.load(document.render())
      deferRefresh()
    }

    /// iCloud can deliver an image after the text that shows it.
    func imagesArrived(_ imports: Int) -> Bool {
      guard imports != self.imports else { return false }
      self.imports = imports
      return markdown.contains("![Image][finetext-") && !Set(draft.inlineImages.keys).isSubset(of: imageIDs)
    }

    func publish() {
      guard let textView else { return }
      let document = DraftEditorDocument(textView.textStorage)
      if document.markdown != markdown {
        markdown = document.markdown
        draft.originalText = markdown
        let ids = Set(document.images.keys)
        if ids != imageIDs {
          draft.replaceInlineImages(document.images)
          imageIDs = ids
        }
        onEdit()
      }
      controller.refresh()
    }

    /// SwiftUI state can't change while it is updating this view.
    private func deferRefresh() { Task { controller.refresh() } }

    func textViewDidChange(_ view: UITextView) {
      guard let textView else { return }
      if view.markedTextRange == nil {
        textView.repairFormat()
        textView.formatTypedMarkdown()
      }
      textView.setNeedsLayout()
      publish()
    }

    func textViewDidChangeSelection(_ view: UITextView) {
      if view.markedTextRange == nil { textView?.syncTypingAttributes() }
      deferRefresh()
    }

    func textViewDidBeginEditing(_ view: UITextView) { deferRefresh() }
    func textViewDidEndEditing(_ view: UITextView) { deferRefresh() }

    // An editable text view normally moves the caret on a tap. Intercept saved citations only.
    private func citation(at tap: UIGestureRecognizer) -> (DraftReference, CGRect)? {
      guard let view = textView else { return nil }
      let point = tap.location(in: view)
      guard let range = view.characterRange(at: point) else { return nil }
      let index = view.offset(from: view.beginningOfDocument, to: range.start)
      guard index >= 0, index < view.textStorage.length,
            let link = DraftMarkdown.inlineStyle(in: view.textStorage.attributes(at: index, effectiveRange: nil)).linkURL,
            let reference = draft.reference(forLink: link) else { return nil }
      let rect = view.firstRect(for: range)
      guard rect.insetBy(dx: -2, dy: -2).contains(point) else { return nil }
      return (reference, rect.offsetBy(dx: -view.bounds.minX, dy: -view.bounds.minY))
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
      citation(at: recognizer) != nil
    }

    @objc func showCitation(_ tap: UITapGestureRecognizer) {
      guard let (reference, rect) = citation(at: tap) else { return }
      Haptics.tap()
      controller.previewRect = rect
      controller.preview = reference
    }

    func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
      guard text == "\n", range.length == 0, view.markedTextRange == nil else { return true }
      return textView?.insertSmartNewline() != true
    }

    func textView(_ view: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
      guard range.length > 0 else { return nil }
      let ask = UIAction(title: "Ask", image: UIImage(systemName: "sparkles")) { [controller] _ in controller.openAsk() }
      let link = UIAction(title: "Link", image: UIImage(systemName: "link")) { [controller] _ in controller.openLink() }
      let reference = UIAction(title: "Reference", image: UIImage(systemName: "quote.opening")) { [controller] _ in
        controller.openReference()
      }
      return UIMenu(children: [ask] + suggestedActions + [link, reference])
    }
  }
}

// MARK: - Text view

final class DraftTextView: UITextView {
  enum Unit { case word, paragraph }

  weak var controller: DraftEditorController?
  /// Runs after formatting, undo and paste. Typing reaches the delegate instead.
  var onChange: () -> Void = {}
  private let storage = NSTextStorage()
  private let decorations = DraftDecorationView()
  private var header: (UIView & UIContentView)?
  private var headerHeight: CGFloat = 0
  private var lastHeight: CGFloat = 0
  private static let readableWidth: CGFloat = 720

  init() {
    // Block decorations need glyph positions, so this uses TextKit 1 like the Mac editor.
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = true
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    super.init(frame: .zero, textContainer: container)
    backgroundColor = .clear
    alwaysBounceVertical = true
    keyboardDismissMode = .interactive
    smartQuotesType = .no
    smartDashesType = .no
    writingToolsBehavior = .limited
    allowedWritingToolsResultOptions = .plainText
    linkTextAttributes = [.foregroundColor: UIColor.tintColor, .underlineStyle: NSUnderlineStyle.single.rawValue]
    typingAttributes = DraftMarkdown.attributes(for: .body)
    accessibilityLabel = "Draft text"
    accessibilityIdentifier = "draftEditor"
    insertSubview(decorations, at: 0)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  // MARK: Layout

  func setHeader(_ content: some View) {
    let configuration = UIHostingConfiguration {
      content
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] in self?.headerChanged($0) }
    }.margins(.all, 0)
    if let header {
      header.configuration = configuration
    } else {
      let view = configuration.makeContentView()
      addSubview(view)
      header = view
    }
  }

  private func headerChanged(_ height: CGFloat) {
    guard abs(height - headerHeight) > 0.5 else { return }
    headerHeight = height
    setNeedsLayout()
  }

  override func layoutSubviews() {
    let side = max(20, (bounds.width - Self.readableWidth) / 2)
    let inset = UIEdgeInsets(top: headerHeight + 16, left: side, bottom: 80, right: side)
    if textContainerInset != inset { textContainerInset = inset }
    super.layoutSubviews()
    header?.frame = CGRect(x: side, y: 0, width: max(0, bounds.width - side * 2), height: max(headerHeight, 1))
    decorations.frame = bounds
    decorations.setNeedsDisplay()
    // The keyboard shrinks the editor. Keep the caret above it.
    if bounds.height < lastHeight, isFirstResponder { scrollRangeToVisible(selectedRange) }
    lastHeight = bounds.height
  }

  /// Taps in the title belong to the title.
  override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
    if !(recognizer is UIPanGestureRecognizer), recognizer.location(in: self).y < headerHeight { return false }
    return super.gestureRecognizerShouldBegin(recognizer)
  }

  // MARK: Content

  func load(_ text: NSAttributedString) {
    let caret = min(selectedRange.location, text.length)
    undoManager?.removeAllActions()
    inputDelegate?.textWillChange(self)
    textStorage.setAttributedString(text)
    inputDelegate?.textDidChange(self)
    selectedRange = NSRange(location: caret, length: 0)
    if text.length == 0 { typingAttributes = DraftMarkdown.attributes(for: .body) } else { syncTypingAttributes() }
    setNeedsLayout()
  }

  /// UIKit records undo for typing only. Formatting restores the text it started from.
  private func change(replacing range: NSRange, caret: NSRange, typing: [NSAttributedString.Key: Any]? = nil, _ body: (NSTextStorage) -> Void) {
    registerUndo()
    inputDelegate?.textWillChange(self)
    textStorage.beginEditing()
    body(textStorage)
    textStorage.endEditing()
    inputDelegate?.textDidChange(self)
    selectedRange = caret
    if let typing { typingAttributes = typing } else { syncTypingAttributes() }
    setNeedsLayout()
    onChange()
  }

  private func registerUndo() {
    let text = NSAttributedString(attributedString: textStorage), range = selectedRange, typing = typingAttributes
    undoManager?.registerUndo(withTarget: self) { view in
      view.change(replacing: range, caret: range, typing: typing) { $0.setAttributedString(text) }
    }
  }

  private func paragraph(at range: NSRange) -> NSRange {
    let length = textStorage.length
    let start = min(range.location, length)
    return (textStorage.string as NSString).paragraphRange(for: NSRange(location: start, length: min(range.length, length - start)))
  }

  private var caretBlock: DraftBlockStyle {
    let line = paragraph(at: NSRange(location: selectedRange.location, length: 0))
    // An empty last line exists only in the typing attributes.
    guard line.length > 0 else { return DraftMarkdown.blockStyle(in: typingAttributes) }
    return DraftMarkdown.blockStyle(in: textStorage.attributes(at: line.location, effectiveRange: nil))
  }

  var currentFormat: (block: DraftBlockStyle, style: DraftMarkdown.InlineStyle) {
    let range = selectedRange
    guard range.length > 0, NSMaxRange(range) <= textStorage.length else {
      var style = DraftMarkdown.inlineStyle(in: typingAttributes)
      style.linkURL = linkRange(at: range.location).map { DraftMarkdown.inlineStyle(in: textStorage.attributes(at: $0.location, effectiveRange: nil)).linkURL } ?? nil
      return (caretBlock, style)
    }
    // A trait is on when the whole selection has it.
    var all = DraftMarkdown.InlineStyle(isBold: true, isItalic: true, isUnderline: true, isStrikethrough: true, isInlineCode: true)
    textStorage.enumerateAttributes(in: range) { attributes, _, _ in
      let style = DraftMarkdown.inlineStyle(in: attributes)
      all.isBold = all.isBold && style.isBold
      all.isItalic = all.isItalic && style.isItalic
      all.isUnderline = all.isUnderline && style.isUnderline
      all.isStrikethrough = all.isStrikethrough && style.isStrikethrough
      all.isInlineCode = all.isInlineCode && style.isInlineCode
      if all.linkURL == nil { all.linkURL = style.linkURL }
    }
    return (DraftMarkdown.blockStyle(in: textStorage.attributes(at: range.location, effectiveRange: nil)), all)
  }

  private func linkRange(at location: Int) -> NSRange? {
    let full = NSRange(location: 0, length: textStorage.length)
    for index in [location, location - 1] where index >= 0 && index < full.length {
      var range = NSRange()
      if textStorage.attribute(.link, at: index, longestEffectiveRange: &range, in: full) != nil { return range }
    }
    return nil
  }

  /// The selection, or the link, word or paragraph at the caret.
  func passage(_ unit: Unit) -> DraftSelection? {
    var range = selectedRange
    if range.length == 0 {
      switch unit {
      case .word:
        if let link = linkRange(at: range.location) {
          range = link
        } else if let caret = selectedTextRange?.start {
          let word = tokenizer.rangeEnclosingPosition(caret, with: .word, inDirection: .storage(.backward))
            ?? tokenizer.rangeEnclosingPosition(caret, with: .word, inDirection: .storage(.forward))
          guard let word else { return nil }
          range = NSRange(location: offset(from: beginningOfDocument, to: word.start), length: offset(from: word.start, to: word.end))
        }
      case .paragraph:
        range = paragraph(at: range)
        while range.length > 0, textStorage.mutableString.character(at: NSMaxRange(range) - 1) == 0x0A { range.length -= 1 }
      }
      guard range.length > 0 else { return nil }
      selectedRange = range
    }
    guard NSMaxRange(range) <= textStorage.length else { return nil }
    let start = max(0, range.location - 80)
    let before = textStorage.mutableString.substring(with: NSRange(location: start, length: range.location - start))
    return DraftSelection(range: range, markdown: DraftEditorDocument(textStorage.attributedSubstring(from: range)).markdown,
                          preceding: before.replacingOccurrences(of: "\u{FFFC}", with: ""))
  }

  // MARK: Formatting

  func applyBlock(_ block: DraftBlockStyle) {
    let caret = selectedRange, range = paragraph(at: caret)
    let style = block == .codeBlock ? DraftMarkdown.InlineStyle() : DraftMarkdown.inlineStyle(in: typingAttributes)
    change(replacing: range, caret: caret, typing: DraftMarkdown.attributes(for: block, style: style)) { storage in
      Self.restyle(storage, in: range) { _, inline in (block, block == .codeBlock ? DraftMarkdown.InlineStyle() : inline) }
    }
  }

  func toggle(_ trait: WritableKeyPath<DraftMarkdown.InlineStyle, Bool>) {
    let range = selectedRange
    if range.length == 0 {
      var style = DraftMarkdown.inlineStyle(in: typingAttributes)
      style[keyPath: trait].toggle()
      typingAttributes = DraftMarkdown.attributes(for: caretBlock, style: style)
      return
    }
    let enabled = !currentFormat.style[keyPath: trait]
    change(replacing: range, caret: range) { storage in
      Self.restyle(storage, in: range) { block, inline in
        var inline = inline
        inline[keyPath: trait] = enabled
        return (block, inline)
      }
    }
  }

  func applyLink(_ target: String?, in range: NSRange) {
    guard range.length > 0, NSMaxRange(range) <= textStorage.length else { return }
    change(replacing: range, caret: range) { storage in
      Self.restyle(storage, in: range) { block, inline in
        var inline = inline
        inline.linkURL = target
        return (block, inline)
      }
    }
  }

  func clearFormatting() {
    let caret = selectedRange, range = paragraph(at: caret)
    // A partial selection keeps its heading or list.
    let whole = caret.length == 0 || caret.length >= range.length - 1
    let target = whole ? range : caret
    change(replacing: target, caret: caret) { storage in
      Self.restyle(storage, in: target) { block, _ in (whole ? .body : block, .init()) }
    }
    if range.length == 0 { typingAttributes = DraftMarkdown.attributes(for: .body) }
  }

  private static func restyle(_ storage: NSTextStorage, in range: NSRange,
                              _ transform: (DraftBlockStyle, DraftMarkdown.InlineStyle) -> (DraftBlockStyle, DraftMarkdown.InlineStyle)) {
    storage.enumerateAttributes(in: range) { attributes, part, _ in
      let (block, inline) = transform(DraftMarkdown.blockStyle(in: attributes), DraftMarkdown.inlineStyle(in: attributes))
      let image = attributes[.attachment]
      var updated = DraftMarkdown.attributes(for: block, style: image == nil ? inline : .init())
      updated[.attachment] = image
      storage.setAttributes(updated, range: part)
    }
  }

  func syncTypingAttributes() {
    guard selectedRange.length == 0, textStorage.length > 0 else { return }
    let line = paragraph(at: selectedRange)
    guard line.length > 0 else { return }
    var inline = DraftMarkdown.InlineStyle()
    if selectedRange.location > line.location {
      inline = DraftMarkdown.inlineStyle(in: textStorage.attributes(at: selectedRange.location - 1, effectiveRange: nil))
      // Typing after a link or code continues as normal text.
      inline.linkURL = nil
      inline.isInlineCode = false
    }
    typingAttributes = DraftMarkdown.attributes(for: caretBlock, style: inline)
  }

  /// Dictation, drops and keyboard suggestions can insert text without the draft's attributes.
  func repairFormat() {
    let range = paragraph(at: NSRange(location: max(0, selectedRange.location - 1), length: min(1, selectedRange.location)))
    guard range.length > 0 else { return }
    var missing: [NSRange] = []
    textStorage.enumerateAttribute(.draftBlockStyle, in: range) { value, part, _ in if value == nil { missing.append(part) } }
    guard !missing.isEmpty else { return }
    let block = DraftMarkdown.blockStyle(in: typingAttributes)
    for part in missing { Self.restyle(textStorage, in: part) { _, inline in (block, inline) } }
  }

  // MARK: Typing

  func formatTypedMarkdown() {
    let caret = selectedRange.location
    guard selectedRange.length == 0, caret <= textStorage.length else { return }
    let block = caretBlock
    guard block != .codeBlock else { return }
    let line = paragraph(at: NSRange(location: caret, length: 0))
    let typed = NSRange(location: line.location, length: caret - line.location)
    let prefix = textStorage.mutableString.substring(with: typed)
    if block == .body, let next = DraftMarkdown.blockTrigger(prefix) {
      let rest = NSRange(location: line.location, length: line.length - typed.length)
      change(replacing: line, caret: NSRange(location: line.location, length: 0), typing: DraftMarkdown.attributes(for: next)) { storage in
        storage.deleteCharacters(in: typed)
        Self.restyle(storage, in: rest) { _, inline in (next, next == .codeBlock ? .init() : inline) }
      }
      Haptics.select()
    } else if let match = DraftMarkdown.inlineTrigger(prefix), !match.text.contains("\u{FFFC}") {
      let range = NSRange(location: caret - match.length, length: match.length)
      let text = NSAttributedString(string: match.text, attributes: DraftMarkdown.attributes(for: block, style: match.style))
      change(replacing: range, caret: NSRange(location: range.location + text.length, length: 0),
             typing: DraftMarkdown.attributes(for: block)) { $0.replaceCharacters(in: range, with: text) }
      Haptics.select()
    }
  }

  /// Lists and quotes continue, headings end, and Return on an empty line leaves the block.
  func insertSmartNewline() -> Bool {
    let block = caretBlock, caret = selectedRange
    let line = paragraph(at: caret)
    let text = textStorage.mutableString.substring(with: line).trimmingCharacters(in: .newlines)
    if block == .body {
      guard text.trimmingCharacters(in: .whitespaces) == "```" else { return false }
      let fence = NSRange(location: line.location, length: text.utf16.count)
      change(replacing: fence, caret: NSRange(location: line.location, length: 0), typing: DraftMarkdown.attributes(for: .codeBlock)) { storage in
        storage.deleteCharacters(in: fence)
        Self.restyle(storage, in: NSRange(location: line.location, length: line.length - fence.length)) { _, _ in (.codeBlock, .init()) }
      }
      return true
    }
    if text.isEmpty && !block.isHeading {
      applyBlock(.body)
      return true
    }
    let next = block.isHeading ? DraftBlockStyle.body : block
    let newline = NSAttributedString(string: "\n", attributes: DraftMarkdown.attributes(for: block))
    let end = caret.location + 1
    change(replacing: caret, caret: NSRange(location: end, length: 0), typing: DraftMarkdown.attributes(for: next)) { storage in
      storage.replaceCharacters(in: caret, with: newline)
    }
    scrollRangeToVisible(selectedRange)
    return true
  }

  override func deleteBackward() {
    let caret = selectedRange
    if caret.length == 0, markedTextRange == nil, caretBlock != .body, paragraph(at: caret).location == caret.location {
      applyBlock(.body)
    } else {
      super.deleteBackward()
    }
  }

  // MARK: Images & clipboard

  func insertImage(_ data: Data) -> Bool {
    guard let image = DraftEditorDocument.image(data, block: caretBlock == .codeBlock ? .body : caretBlock) else { return false }
    insert(image)
    return true
  }

  private func insert(_ text: NSAttributedString) {
    let range = selectedRange
    change(replacing: range, caret: NSRange(location: range.location + text.length, length: 0)) { $0.replaceCharacters(in: range, with: text) }
    scrollRangeToVisible(selectedRange)
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(paste(_:)) { return UIPasteboard.general.hasStrings || UIPasteboard.general.hasImages }
    return super.canPerformAction(action, withSender: sender)
  }

  override func paste(_ sender: Any?) {
    let board = UIPasteboard.general
    if let data = board.data(forPasteboardType: DraftEditorDocument.pasteboardType),
       let document = try? PropertyListDecoder().decode(DraftEditorDocument.self, from: data) {
      insert(document.render())
    } else if let data = [UTType.gif, .png, .jpeg, .heic, .tiff].lazy.compactMap({ board.data(forPasteboardType: $0.identifier) }).first,
              insertImage(data) {
      return
    } else if let string = board.string {
      insert(DraftMarkdown.containsMarkdownSyntax(string) ? DraftMarkdown.attributedString(fromMarkdown: string)
        : NSAttributedString(string: string, attributes: DraftMarkdown.attributes(for: caretBlock)))
    }
  }

  override func copy(_ sender: Any?) {
    let range = selectedRange
    guard range.length > 0 else { return }
    let document = DraftEditorDocument(textStorage.attributedSubstring(from: range))
    var item: [String: Any] = [UTType.utf8PlainText.identifier: DraftImageReference.removingImages(from: document.markdown)]
    if let data = try? PropertyListEncoder().encode(document) { item[DraftEditorDocument.pasteboardType] = data }
    if range.length == 1, let image = document.images.values.first { item[UTType.png.identifier] = UIImage(data: image)?.pngData() }
    UIPasteboard.general.setItems([item])
  }

  override func cut(_ sender: Any?) {
    guard selectedRange.length > 0 else { return }
    copy(sender)
    insert(NSAttributedString())
  }

  // MARK: Hardware keyboard

  override var keyCommands: [UIKeyCommand]? {
    let commands: [(String, UIKeyModifierFlags, String)] = [
      ("b", .command, "Bold"), ("i", .command, "Italic"), ("u", .command, "Underline"), ("e", .command, "Inline Code"),
      ("x", [.command, .shift], "Strikethrough"), ("k", .command, "Link"), ("j", .command, "Ask"),
      ("0", [.command, .alternate], "Text"), ("1", [.command, .alternate], "Heading 1"),
      ("2", [.command, .alternate], "Heading 2"), ("3", [.command, .alternate], "Heading 3"),
    ]
    return commands.map { input, modifiers, title in
      let command = UIKeyCommand(title: title, action: #selector(runCommand(_:)), input: input, modifierFlags: modifiers)
      command.wantsPriorityOverSystemBehavior = true
      return command
    }
  }

  @objc private func runCommand(_ command: UIKeyCommand) {
    switch command.input {
    case "b": controller?.toggle(\.isBold)
    case "i": controller?.toggle(\.isItalic)
    case "u": controller?.toggle(\.isUnderline)
    case "e": controller?.toggle(\.isInlineCode)
    case "x": controller?.toggle(\.isStrikethrough)
    case "k": controller?.openLink()
    case "j": controller?.openAsk()
    case "0": controller?.apply(.body)
    case "1": controller?.apply(.heading1)
    case "2": controller?.apply(.heading2)
    case "3": controller?.apply(.heading3)
    default: break
    }
  }
}

// MARK: - Block decorations

/// Bullets, numbers, quote bars and code boxes behind the visible text.
private final class DraftDecorationView: UIView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear
    isUserInteractionEnabled = false
    contentMode = .redraw
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func draw(_ rect: CGRect) {
    guard let view = superview as? DraftTextView, let context = UIGraphicsGetCurrentContext() else { return }
    let layout = view.layoutManager, container = view.textContainer, storage = view.textStorage
    let text = storage.string as NSString
    let origin = CGPoint(x: view.textContainerInset.left, y: view.textContainerInset.top)
    // This view covers the visible bounds. Draw in the text view's coordinates.
    context.translateBy(x: -frame.minX, y: -frame.minY)
    let visible = layout.characterRange(
      forGlyphRange: layout.glyphRange(forBoundingRect: view.bounds.offsetBy(dx: -origin.x, dy: -origin.y), in: container),
      actualGlyphRange: nil)

    var number = 0
    var code: CGRect?
    func flush() {
      guard let box = code else { return }
      let path = UIBezierPath(roundedRect: CGRect(x: origin.x, y: box.minY - 4, width: container.size.width, height: box.height + 8), cornerRadius: 10)
      UIColor.label.withAlphaComponent(0.055).setFill()
      path.fill()
      code = nil
    }
    func decorate(_ block: DraftBlockStyle, line: CGRect, whole: CGRect) {
      let font = DraftMarkdown.font(for: .body, style: .init())
      switch block {
      case .bulletList:
        ("•" as NSString).draw(at: CGPoint(x: origin.x + 7, y: line.minY),
                               withAttributes: [.font: font, .foregroundColor: UIColor.secondaryLabel])
      case .numberedList:
        let label = "\(number)." as NSString
        let attributes: [NSAttributedString.Key: Any] = [
          .font: UIFont.monospacedDigitSystemFont(ofSize: font.pointSize - 1, weight: .medium), .foregroundColor: UIColor.secondaryLabel,
        ]
        label.draw(at: CGPoint(x: origin.x + max(0, 22 - label.size(withAttributes: attributes).width), y: line.minY + 1), withAttributes: attributes)
      case .blockquote:
        tintColor.withAlphaComponent(0.55).setFill()
        UIBezierPath(roundedRect: CGRect(x: origin.x + 4, y: whole.minY, width: 3, height: max(18, whole.height - 4)), cornerRadius: 1.5).fill()
      case .codeBlock:
        code = code?.union(whole) ?? whole
      case .body, .heading1, .heading2, .heading3:
        break
      }
      if block != .codeBlock { flush() }
    }

    var cursor = 0
    while cursor < text.length, cursor <= NSMaxRange(visible) {
      let range = text.lineRange(for: NSRange(location: cursor, length: 0))
      let block = DraftMarkdown.blockStyle(in: storage.attributes(at: range.location, effectiveRange: nil))
      number = block == .numberedList ? number + 1 : 0
      if block == .codeBlock || NSMaxRange(range) >= visible.location {
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        decorate(block, line: layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y),
                 whole: layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y))
      }
      cursor = max(NSMaxRange(range), cursor + 1)
    }
    // The empty last line has no characters yet, only typing attributes.
    if text.length == 0 || (cursor >= text.length && text.character(at: text.length - 1) == 0x0A) {
      let block = DraftMarkdown.blockStyle(in: view.typingAttributes)
      var line = layout.extraLineFragmentRect.offsetBy(dx: origin.x, dy: origin.y)
      if line.height == 0 { line = CGRect(x: origin.x, y: origin.y, width: container.size.width, height: 24) }
      number = block == .numberedList ? number + 1 : 0
      if view.selectedRange.location >= text.length { decorate(block, line: line, whole: line) }
      if text.length == 0, block == .body {
        ("Write or paste your text here…" as NSString).draw(at: line.origin, withAttributes: [
          .font: DraftMarkdown.font(for: .body, style: .init()), .foregroundColor: UIColor.placeholderText,
        ])
      }
    }
    flush()
  }
}

// MARK: - Images in text

/// Markdown plus the original image bytes. Attachments keep them, so undo can bring an image back.
struct DraftEditorDocument: Codable {
  static let pasteboardType = "app.rxlab.finetext.draft-selection"
  let markdown: String
  let images: [String: Data]

  init(markdown: String, images: [String: Data]) {
    self.markdown = markdown
    self.images = images
  }

  @MainActor init(_ text: NSAttributedString) {
    let source = NSMutableAttributedString(attributedString: text)
    var images: [String: Data] = [:]
    text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length), options: .reverse) { value, range, _ in
      guard let image = value as? DraftImageAttachment else { return }
      images[image.id] = image.data
      let block = DraftMarkdown.blockStyle(in: text.attributes(at: range.location, effectiveRange: nil))
      source.replaceCharacters(in: range, with: NSAttributedString(
        string: String(repeating: DraftImageReference.marker(image.id), count: range.length), attributes: DraftMarkdown.attributes(for: block)))
    }
    self.init(markdown: DraftMarkdown.markdown(from: source), images: images)
  }

  @MainActor func render() -> NSAttributedString {
    let text = DraftMarkdown.attributedString(fromMarkdown: markdown)
    guard !images.isEmpty else { return text }
    let string = text.string
    for match in DraftImageReference.pattern.matches(in: string, range: NSRange(location: 0, length: text.length)).reversed() {
      let id = (string as NSString).substring(with: match.range(at: 1))
      let block = DraftMarkdown.blockStyle(in: text.attributes(at: match.range.location, effectiveRange: nil))
      if let data = images[id], let image = Self.image(data, id: id, block: block) { text.replaceCharacters(in: match.range, with: image) }
    }
    return text
  }

  @MainActor static func image(_ data: Data, id: String = UUID().uuidString, block: DraftBlockStyle) -> NSAttributedString? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536,
          ] as CFDictionary) else { return nil }
    let attachment = DraftImageAttachment(id: id, data: data, preview: UIImage(cgImage: preview))
    let result = NSMutableAttributedString(attachment: attachment)
    result.addAttributes(DraftMarkdown.attributes(for: block), range: NSRange(location: 0, length: 1))
    return result
  }
}

private final class DraftImageAttachment: NSTextAttachment {
  let id: String
  let data: Data
  private let size: CGSize

  init(id: String, data: Data, preview: UIImage) {
    self.id = id
    self.data = data
    size = preview.size
    super.init(data: nil, ofType: nil)
    image = preview
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func attachmentBounds(for container: NSTextContainer?, proposedLineFragment line: CGRect, glyphPosition: CGPoint,
                                 characterIndex: Int) -> CGRect {
    let width = max(1, line.width - glyphPosition.x)
    let scale = min(1, width / size.width, 440 / size.height)
    return CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
  }
}
