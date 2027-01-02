import AppKit
import SwiftUI

/// Ranges use TextKit offsets, never offsets into the serialized Markdown.
/// The newline belongs to its preceding block but is excluded from its content.
struct DraftBlock: Equatable {
  let range: NSRange
  let style: DraftBlockStyle
  let isMedia: Bool
  var start: Int { range.location }
  var end: Int { NSMaxRange(range) }

  init(in text: NSAttributedString, at location: Int) {
    let string = text.string as NSString
    func paragraph(_ index: Int) -> NSRange {
      string.paragraphRange(for: NSRange(location: index, length: 0))
    }
    func kind(_ index: Int) -> DraftBlockStyle {
      guard index < text.length else { return .body }
      return DraftMarkdown.blockStyle(in: text.attributes(at: index, effectiveRange: nil))
    }
    var span = paragraph(min(location, text.length))
    let style = kind(span.location)
    if style == .codeBlock {
      // One fenced code block may cover several paragraphs.
      while span.location > 0, kind(span.location - 1) == .codeBlock {
        span = NSUnionRange(paragraph(span.location - 1), span)
      }
      while NSMaxRange(span) < text.length, kind(NSMaxRange(span)) == .codeBlock {
        span = NSUnionRange(span, paragraph(NSMaxRange(span)))
      }
    }
    if span.length > 0, string.character(at: NSMaxRange(span) - 1) == 10 { span.length -= 1 }
    self.range = span
    self.style = style
    isMedia = span.length == 1 && text.attribute(.attachment, at: span.location, effectiveRange: nil) != nil
  }

  enum Action { case duplicate, delete, up, down, moveTo(DraftBlock), turnInto(DraftBlockStyle) }
}

enum DraftBlockCommand: Hashable {
  case text(DraftBlockStyle), image, generate, media, video, generateVideo, motion, research

  var title: String {
    switch self {
    case .text(let style): style.title
    case .image: "Image"
    case .generate: "Generate Image"
    case .media: "Media Library"
    case .video: "Video"
    case .generateVideo: "Generate Video"
    case .motion: "Motion Video"
    case .research: "Research"
    }
  }

  var symbol: String {
    switch self {
    case .text(let style): style.symbolName
    case .image: "photo"
    case .generate: "sparkles"
    case .media: "photo.on.rectangle"
    case .video: "video"
    case .generateVideo: "film"
    case .motion: "wand.and.stars"
    case .research: "globe"
    }
  }

  var hint: String {
    switch self {
    case .text(.body): "Paragraph"
    case .text(.heading1): "H1"
    case .text(.heading2): "H2"
    case .text(.heading3): "H3"
    case .text(.bulletList): "•"
    case .text(.numberedList): "1."
    case .text(.blockquote): ">"
    case .text(.codeBlock): "</>"
    case .image: "Upload"
    case .generate: "Agent"
    case .media: "Reuse"
    case .video: "Upload"
    case .generateVideo: "Film Studio"
    case .motion: "Live preview"
    case .research: "↵"
    }
  }

  static func matching(_ query: String) -> [Self] {
    let all: [Self] = [.text(.body), .image, .generate, .video, .generateVideo, .motion, .media]
      + DraftBlockStyle.allCases.dropFirst().map(Self.text)
    return all.filter { command in
      let aliases = switch command {
      case .image: "img photo file picture local"
      case .generate: "ai draw illustrate"
      case .media: "gallery photos"
      case .video: "movie clip mp4"
      case .motion: "animation remotion"
      case .text(.blockquote): "blockquote"
      case .text(.bulletList): "unordered"
      case .text(.numberedList): "ordered"
      default: ""
      }
      return query.isEmpty || "\(command.title) \(command.hint) \(aliases)".localizedCaseInsensitiveContains(query)
    }
  }

  /// Keep paths, URLs and email addresses literal.
  static func trigger(in text: NSString, caret: Int, prefix: String = "/") -> NSRange? {
    guard caret > 0, caret <= text.length else { return nil }
    let start = max(0, caret - 32)
    let marker = text.range(of: prefix, options: .backwards, range: NSRange(location: start, length: caret - start))
    guard marker.location != NSNotFound else { return nil }
    if marker.location > 0 {
      guard let previous = UnicodeScalar(text.character(at: marker.location - 1)),
            CharacterSet.whitespacesAndNewlines.contains(previous) else { return nil }
    }
    let query = text.substring(with: NSRange(location: marker.location + 1, length: caret - marker.location - 1))
    guard query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " }) else { return nil }
    return NSRange(location: marker.location, length: caret - marker.location)
  }
}

struct DraftCommandMenu {
  let range: NSRange
  let items: [DraftBlockCommand]
  var anchor: CGRect
  var index = 0
  var selection: NSRange?
  var expectedSelection: NSRange { selection ?? NSRange(location: NSMaxRange(range), length: 0) }
}

struct DraftResearchRequest: Identifiable {
  let id = UUID()
  let range: NSRange
  let revision: UUID
  let anchor: CGRect
}

struct DraftMediaRequest: Identifiable {
  enum Source: String, CaseIterable { case upload = "Upload", generate = "Generate", library = "Media Library" }
  let id = UUID()
  let source: Source
  let video: Bool
  let motion: Bool
  let prompt: String
  let location: Int
  let revision: UUID
  var target: DraftMediaTarget?
}

extension RichDraftTextView {
  /// Keep each block operation a single native undo step, including its paragraph breaks.
  @discardableResult
  func replaceBlocks(_ range: NSRange, with content: NSAttributedString, caret: Int, style: DraftBlockStyle) -> Bool {
    guard let storage = textStorage, isEditable, NSMaxRange(range) <= storage.length,
          shouldChangeText(in: range, replacementString: content.string) else { return false }
    storage.replaceCharacters(in: range, with: content)
    setSelectedRange(NSRange(location: caret, length: 0))
    typingAttributes = DraftMarkdown.attributes(for: style)
    didChangeText()
    scrollRangeToVisible(selectedRange())
    needsDisplay = true
    return true
  }

  private func newline(_ style: DraftBlockStyle) -> NSAttributedString {
    NSAttributedString(string: "\n", attributes: DraftMarkdown.attributes(for: style))
  }

  func performBlockAction(_ action: DraftBlock.Action, on block: DraftBlock) {
    guard let storage = textStorage, block == DraftBlock(in: storage, at: block.start) else { return }
    let hasNext = block.end < storage.length
    let content = storage.attributedSubstring(from: block.range)
    let replacement = NSMutableAttributedString()
    switch action {
    case .turnInto(let style):
      guard !block.isMedia else { return }
      setSelectedRange(block.range)
      applyBlockStyle(style)
      setSelectedRange(NSRange(location: block.end, length: 0))
      typingAttributes = DraftMarkdown.attributes(for: style)
    case .duplicate:
      replacement.append(newline(block.style))
      replacement.append(content)
      replaceBlocks(NSRange(location: block.end, length: 0), with: replacement,
                    caret: block.end + 1, style: block.style)
    case .delete:
      var range = block.range
      if hasNext { range.length += 1 }
      else if block.start > 0 { range.location -= 1; range.length += 1 }
      replaceBlocks(range, with: replacement, caret: range.location, style: .body)
      syncTypingAttributesForCaret()
    case .up:
      guard block.start > 0 else { return }
      performBlockAction(.moveTo(DraftBlock(in: storage, at: block.start - 1)), on: block)
    case .down:
      guard hasNext else { return }
      performBlockAction(.moveTo(DraftBlock(in: storage, at: block.end + 1)), on: block)
    case .moveTo(let target):
      guard target != block, target == DraftBlock(in: storage, at: target.start) else { return }
      let upward = target.start < block.start
      let start = min(block.start, target.start)
      let end = max(block.end, target.end)
      let rest = upward ? NSRange(location: start, length: block.start - start - 1)
                        : NSRange(location: block.end + 1, length: end - block.end - 1)
      let others = storage.attributedSubstring(from: rest)
      let otherStyle = upward ? DraftBlock(in: storage, at: block.start - 1).style : target.style
      replacement.append(upward ? content : others)
      replacement.append(newline(upward ? block.style : otherStyle))
      replacement.append(upward ? others : content)
      if end < storage.length { replacement.append(newline(upward ? otherStyle : block.style)) }
      replaceBlocks(NSRange(location: start, length: replacement.length), with: replacement,
                    caret: upward ? start : start + rest.length + 1, style: block.style)
    }
  }

  func insertTextBlock(_ style: DraftBlockStyle, replacing command: NSRange) {
    guard let storage = textStorage, NSMaxRange(command) <= storage.length else { return }
    let block = DraftBlock(in: storage, at: command.location)
    let replacement = NSMutableAttributedString()
    if command.location > block.start { replacement.append(newline(block.style)) }
    let caret = command.location + replacement.length
    // On an empty line style its terminator, otherwise leave the following text intact.
    var range = command
    if NSMaxRange(command) < storage.length {
      if NSMaxRange(command) == block.end { range.length += 1 }
      replacement.append(newline(style))
    }
    replaceBlocks(range, with: replacement, caret: caret, style: style)
  }

  @discardableResult
  func insertMediaBlock(_ image: NSAttributedString, at location: Int) -> Bool {
    guard let storage = textStorage, location <= storage.length else { return false }
    let block = DraftBlock(in: storage, at: location)
    let replacement = NSMutableAttributedString()
    if location > block.start { replacement.append(newline(block.style)) }
    replacement.append(image)
    replacement.append(newline(.body))
    // Reuse the line break on an empty line or at a paragraph boundary.
    let consume = location == block.end && location < storage.length
    let range = NSRange(location: location, length: consume ? 1 : 0)
    let inserted = replaceBlocks(range, with: replacement, caret: location + replacement.length, style: .body)
    if inserted { syncTypingAttributesForCaret() }
    return inserted
  }
}

extension RichDraftEditorController {
  struct Handle {
    let block: DraftBlock
    let centerY: CGFloat
    let bounds: CGRect
    let canMoveDown: Bool
  }

  func handleAt(_ point: CGPoint) -> Handle? {
    guard let tv = textView, let storage = tv.textStorage, let layout = tv.layoutManager,
          let container = tv.textContainer, commandMenu == nil, !showToolbar else { return nil }
    let y = point.y + tv.visibleRect.minY - tv.textContainerOrigin.y
    let glyph = layout.glyphIndex(for: NSPoint(x: 0, y: max(0, y)), in: container)
    let location = glyph < layout.numberOfGlyphs && (layout.extraLineFragmentRect.isEmpty || y < layout.extraLineFragmentRect.minY)
      ? layout.characterIndexForGlyph(at: glyph) : storage.length
    let block = DraftBlock(in: storage, at: location)
    var top: NSRect
    if block.start < storage.length {
      top = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: block.start), effectiveRange: nil)
    } else {
      top = layout.extraLineFragmentRect
    }
    let offset = tv.textContainerOrigin.y - tv.visibleRect.minY
    let rect = block.range.length == 0 ? top : layout.boundingRect(
      forGlyphRange: layout.glyphRange(forCharacterRange: block.range, actualCharacterRange: nil), in: container)
    let center = top.minY + min(16, max(11, top.height / 2)) + offset
    return Handle(block: block, centerY: max(11, center), bounds: rect.offsetBy(dx: 0, dy: offset),
                  canMoveDown: block.end < storage.length)
  }

  func hover(_ point: CGPoint) {
    let next = handleAt(point)
    if handle?.block != next?.block || handle?.centerY != next?.centerY { handle = next }
  }

  func act(_ action: DraftBlock.Action, on block: DraftBlock) {
    handle = nil
    restoreEditorFocus()
    textView?.performBlockAction(action, on: block)
  }

  func add(after block: DraftBlock) {
    guard let tv = textView else { return }
    handle = nil
    restoreEditorFocus()
    let target = NSRange(location: block.end, length: 0)
    tv.setSelectedRange(target)
    tv.scrollRangeToVisible(target)
    showCommands(range: target, query: "")
  }

  func updateCommands() {
    guard let tv = textView, !tv.hasMarkedText(), tv.selectedRange().length == 0,
          DraftMarkdown.blockStyle(in: tv.typingAttributes) != .codeBlock else {
      commandMenu = nil
      return
    }
    let text = tv.string as NSString
    let caret = tv.selectedRange().location
    if let range = DraftBlockCommand.trigger(in: text, caret: caret, prefix: "@"),
       "research".hasPrefix(text.substring(with: range).dropFirst().lowercased()),
       let rect = caretRect(at: range.location) {
      commandMenu = DraftCommandMenu(range: range, items: [.research], anchor: rect)
    } else if let range = DraftBlockCommand.trigger(in: text, caret: caret) {
      showCommands(range: range, query: String(text.substring(with: range).dropFirst()))
    } else {
      commandMenu = nil
    }
  }

  func researchSelection(showMenu: Bool) -> Bool {
    guard let tv = textView, canResearchSelection else { return false }
    let range = tv.selectedRange()
    guard let rect = caretRect(at: range.location) ?? caretRect(at: NSMaxRange(range)) else { return false }
    if showMenu {
      commandMenu = DraftCommandMenu(range: range, items: [.research], anchor: rect, selection: range)
    } else {
      researchRequest = DraftResearchRequest(range: range, revision: revision, anchor: rect)
    }
    return true
  }

  private func showCommands(range: NSRange, query: String) {
    let items = DraftBlockCommand.matching(query)
    guard !items.isEmpty, let rect = caretRect(at: range.location) else { commandMenu = nil; return }
    handle = nil
    commandMenu = DraftCommandMenu(range: range, items: items, anchor: rect)
  }

  func repositionCommands() {
    handle = nil
    guard let menu = commandMenu else { return }
    guard let rect = caretRect(at: menu.range.location) else { commandMenu = nil; return }
    if menu.anchor != rect { commandMenu?.anchor = rect }
  }

  private func caretRect(at index: Int) -> CGRect? {
    guard let tv = textView, let window = tv.window, index <= tv.string.utf16.count else { return nil }
    let screen = tv.firstRect(forCharacterRange: NSRange(location: index, length: 0), actualRange: nil)
    let local = tv.convert(window.convertFromScreen(screen), from: nil)
    guard local.maxY >= tv.visibleRect.minY, local.minY <= tv.visibleRect.maxY else { return nil }
    return local.offsetBy(dx: -tv.visibleRect.minX, dy: -tv.visibleRect.minY)
  }

  func choose(_ command: DraftBlockCommand) {
    guard let menu = commandMenu, let tv = textView,
          tv.selectedRange() == menu.expectedSelection else { return }
    commandMenu = nil
    restoreEditorFocus()
    if command == .research {
      if menu.selection == nil {
        let style = DraftMarkdown.blockStyle(in: tv.typingAttributes)
        guard tv.replaceBlocks(menu.range, with: NSAttributedString(), caret: menu.range.location, style: style) else { return }
      }
      researchRequest = DraftResearchRequest(range: tv.selectedRange(), revision: revision, anchor: menu.anchor)
    } else if case .text(let style) = command {
      tv.insertTextBlock(style, replacing: menu.range)
    } else {
      if menu.range.length > 0 {
        guard tv.replaceBlocks(menu.range, with: NSAttributedString(), caret: menu.range.location, style: .body) else { return }
      }
      switch command {
      case .generate: openMedia(.generate)
      case .video: openMedia(.upload, video: true)
      case .generateVideo, .motion: openMedia(.generate, video: true, motion: command == .motion)
      case .media: openMedia(.library)
      default: openMedia(.upload)
      }
    }
  }

  func openMedia(_ source: DraftMediaRequest.Source, video: Bool = false, motion: Bool = false, usingSelection: Bool = false) {
    guard let tv = textView, let storage = tv.textStorage else { return }
    let range = tv.selectedRange()
    guard NSMaxRange(range) <= storage.length else { return }
    var location = NSMaxRange(range)
    var prompt = ""
    if usingSelection, let selection {
      prompt = selection.text.trimmed
      guard !prompt.isEmpty else { return }
      // Illustration belongs below the last selected paragraph. Keep its words and inline formatting.
      location = DraftBlock(in: storage, at: max(0, NSMaxRange(selection.range) - 1)).end
    }
    commandMenu = nil
    showToolbar = false
    handle = nil
    mediaRequest = DraftMediaRequest(source: source, video: video, motion: motion, prompt: prompt, location: location, revision: revision)
  }

  func insert(_ image: NSAttributedString, for request: DraftMediaRequest) -> Bool {
    guard revision == request.revision, let tv = textView else { return false }
    return tv.insertMediaBlock(image, at: request.location)
  }
}

struct DraftBlockHandle: View {
  let controller: RichDraftEditorController
  let handle: RichDraftEditorController.Handle

  let drag: GestureState<CGPoint?>

  private func showActions() {
    guard let tv = controller.textView else { return }
    let block = handle.block
    let menu = LazyPullDownMenu.LazyNSMenu()
    let delegate = LazyPullDownMenu.Coordinator()
    menu.delegate = delegate
    menu.keepsTitleItem = false
    menu.builder = {
      var items: [MenuEntry] = []
      if !block.isMedia {
        items.append(.submenu("Turn Into", symbol: "textformat") {
          DraftBlockStyle.allCases.map { style in
            .action(style.title, symbol: style.symbolName, checked: style == block.style) {
              controller.act(.turnInto(style), on: block)
            }
          }
        })
      }
      items.append(.action("Duplicate", symbol: "plus.square.on.square") { controller.act(.duplicate, on: block) })
      items.append(.action("Move Up", symbol: "arrow.up", enabled: block.start > 0) { controller.act(.up, on: block) })
      items.append(.action("Move Down", symbol: "arrow.down", enabled: handle.canMoveDown) { controller.act(.down, on: block) })
      items.append(.separator)
      items.append(.action("Delete Block", symbol: "trash") { controller.act(.delete, on: block) })
      return items
    }
    delegate.menuNeedsUpdate(menu)
    _ = withExtendedLifetime(delegate) {
      menu.popUp(positioning: nil, at: NSPoint(x: 44, y: tv.visibleRect.minY + handle.centerY), in: tv)
    }
  }

  var body: some View {
    let block = handle.block
    HStack(spacing: 0) {
      Button { controller.add(after: block) } label: {
        Image(systemName: "plus").frame(width: 21, height: 22).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Add a block below")
      .accessibilityLabel("Add block")
      VStack(spacing: 2) {
        ForEach(0..<3, id: \.self) { _ in
          HStack(spacing: 2) {
            Circle().frame(width: 3, height: 3)
            Circle().frame(width: 3, height: 3)
          }
        }
      }
        .frame(width: 18, height: 22).contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .help("Drag to move or click for block actions")
        .accessibilityLabel("Block actions").accessibilityAddTraits(.isButton)
        .accessibilityAction { showActions() }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("draftBlocks"))
          .updating(drag) { value, point, _ in point = value.location }
          .onEnded { value in
            if let target = controller.handleAt(value.location), target.block != block {
              controller.act(.moveTo(target.block), on: block)
            }
          }
          .exclusively(before: TapGesture().onEnded { showActions() }))
    }
    .font(.system(size: 12, weight: .medium))
    .foregroundStyle(.secondary)
    .position(x: 22, y: handle.centerY)
  }
}

struct DraftCommandPicker: View {
  let controller: RichDraftEditorController
  let menu: DraftCommandMenu
  let size: CGSize
  private let rowHeight: CGFloat = 34

  var body: some View {
    let width = min(276, size.width - 12)
    let above = menu.anchor.minY - 10
    let below = size.height - menu.anchor.maxY - 10
    let desired = CGFloat(menu.items.count) * rowHeight + 38
    let height = min(desired, 310, max(90, max(above, below)))
    let showBelow = below >= height || below >= above
    let y = showBelow ? menu.anchor.maxY + 5 : menu.anchor.minY - height - 5
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(menu.items == [.research] ? "Agents" : "Blocks").fontWeight(.semibold)
        Spacer()
        Text(menu.items == [.research] ? (menu.selection == nil ? "New block" : "Edit selection") : "↑ ↓   Navigate    ↵   Insert")
      }
      .font(.caption).foregroundStyle(.secondary)
      .padding(.horizontal, 10).frame(height: 26)
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            ForEach(menu.items.indices, id: \.self) { index in
              let item = menu.items[index]
              Button { controller.choose(item) } label: {
                HStack(spacing: 10) {
                  Image(systemName: item.symbol).frame(width: 24)
                    .foregroundStyle(item == .generate || item == .research ? Color.accentColor : .secondary)
                  Text(item.title)
                  Spacer()
                  Text(item.hint).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .frame(height: rowHeight)
                .background(index == menu.index ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .accessibilityAddTraits(index == menu.index ? .isSelected : [])
              .onContinuousHover { phase in
                if case .active = phase, controller.commandMenu?.index != index { controller.commandMenu?.index = index }
              }
              .id(index)
            }
          }
        }
        .onChange(of: menu.index) { _, index in proxy.scrollTo(index) }
        .onChange(of: menu.items) { proxy.scrollTo(0, anchor: .top) }
      }
    }
    .padding(6)
    .frame(width: width, height: height)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.65), lineWidth: 0.75))
    .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    .offset(x: max(6, min(menu.anchor.minX, size.width - width - 6)), y: max(4, y))
  }
}
