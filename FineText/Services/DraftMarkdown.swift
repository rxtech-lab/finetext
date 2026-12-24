#if os(macOS)
import AppKit
typealias DraftFont = NSFont
#else
import UIKit
typealias DraftFont = UIFont
#endif
import Foundation
import SwiftUI

// MARK: - Block & Inline Semantic Types

/// Paragraph-level formatting supported by FineText's Notion-style rich draft editor.
enum DraftBlockStyle: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
  case body
  case heading1
  case heading2
  case heading3
  case bulletList
  case numberedList
  case blockquote
  case codeBlock

  var id: String { rawValue }

  var title: String {
    switch self {
    case .body: "Text"
    case .heading1: "Heading 1"
    case .heading2: "Heading 2"
    case .heading3: "Heading 3"
    case .bulletList: "Bulleted List"
    case .numberedList: "Numbered List"
    case .blockquote: "Quote"
    case .codeBlock: "Code Block"
    }
  }

  var shortLabel: String {
    switch self {
    case .body: "Text"
    case .heading1: "H1"
    case .heading2: "H2"
    case .heading3: "H3"
    case .bulletList: "List"
    case .numberedList: "1."
    case .blockquote: "Quote"
    case .codeBlock: "Code"
    }
  }

  var symbolName: String {
    switch self {
    case .body: "text.alignleft"
    case .heading1: "textformat.size.larger"
    case .heading2: "textformat.size"
    case .heading3: "textformat.size.smaller"
    case .bulletList: "list.bullet"
    case .numberedList: "list.number"
    case .blockquote: "text.quote"
    case .codeBlock: "chevron.left.forwardslash.chevron.right"
    }
  }

  var isHeading: Bool {
    self == .heading1 || self == .heading2 || self == .heading3
  }

  var isList: Bool {
    self == .bulletList || self == .numberedList
  }
}

/// Output formatting capability of a destination platform or rewrite preset.
enum PlatformTextFormat: String, Codable, Hashable, Sendable {
  case plainText
  case markdown

  var displayName: String {
    switch self {
    case .plainText: "Plain text"
    case .markdown: "Markdown"
    }
  }
}

/// Step-level formatting preference for workflow rewrite steps.
enum RewriteOutputFormat: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
  case automatic
  case plainText
  case markdown

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .automatic: "Automatic"
    case .plainText: "Plain text"
    case .markdown: "Keep Markdown"
    }
  }
}

/// Decides whether a platform rewrite should keep Markdown syntax or convert to plain text.
enum PlatformFormattingPolicy {
  private static let markdownPresetIDs: Set<String> = [
    "blog",
    "reddit",
    "redditComment",
  ]

  private static let plainTextPresetIDs: Set<String> = [
    "x", "xLongPost", "xReply", "xThread",
    "threads", "instagram", "facebook",
    "linkedin", "linkedinComment", "linkedinChat",
    "youtube", "youtubeComment", "youtubeTitle", "youtubeDescription",
    "tiktok",
    "productHunt", "productHuntComment", "productHuntReply",
    "productHuntTagline", "productHuntDescription", "productHuntMakerComment",
    "email", "emailSend", "emailReply",
    "message",
  ]

  /// Resolves the output format for a rewrite step, Composer preset, or Quick Edit rewrite.
  static func preferredFormat(
    for platform: PublishingPlatform?,
    presetID: String? = nil,
    presetTemplate: String? = nil,
    instructions: String? = nil,
    override: RewriteOutputFormat = .automatic
  ) -> PlatformTextFormat {
    switch override {
    case .plainText: return .plainText
    case .markdown: return .markdown
    case .automatic: break
    }

    // Explicit platform connectors dictate whether Markdown syntax is supported by the destination.
    if let platform {
      return platform.textFormat
    }

    // Preset ID and template rules for Quick Edit / platform-agnostic rewrites.
    if let presetID = presetID?.trimmingCharacters(in: .whitespacesAndNewlines), !presetID.isEmpty {
      if markdownPresetIDs.contains(presetID) { return .markdown }
      if plainTextPresetIDs.contains(presetID) { return .plainText }
    }

    if let hint = formatHint(in: presetTemplate) {
      return hint
    }

    if let hint = formatHint(in: instructions) {
      return hint
    }

    // Shared pre-split workflow steps keep Markdown so downstream platform branches can adapt it.
    return .markdown
  }

  /// Prompt guidance appended to rewrite instructions so models match the destination's formatting support.
  static func promptInstruction(for format: PlatformTextFormat, platformName: String) -> String {
    switch format {
    case .markdown:
      return "Formatting: \(platformName) supports Markdown. Preserve meaningful rich formatting from the source using clean Markdown syntax (headings, **bold**, *italic*, lists, blockquotes, inline code, and [label](url) links) where appropriate."
    case .plainText:
      return "Formatting: \(platformName) only supports plain text. Do NOT output Markdown syntax (no **bold**, *italic*, ~~strikethrough~~, # headings, `code` backticks, > quote markers, or [label](url) links). Convert headings, emphasis, lists, and links into clean, natural plain text (keep URLs readable and preserve any #hashtags or @mentions)."
    }
  }

  /// Enforces the resolved formatting policy on finished text (safely handling structured XML fields).
  static func normalizeOutput(_ text: String, for format: PlatformTextFormat, fields: [PresetField]? = nil) -> String {
    guard format == .plainText else { return text }
    if let fields, let parsed = StructuredOutput.parse(text, fields: fields) {
      var normalized: [String: String] = [:]
      for field in fields {
        let value = parsed[field.id] ?? ""
        normalized[field.id] = DraftMarkdown.plainText(fromMarkdown: value)
      }
      return StructuredOutput.compose(normalized, fields: fields)
    }
    return DraftMarkdown.plainText(fromMarkdown: text)
  }

  private static func formatHint(in text: String?) -> PlatformTextFormat? {
    guard let raw = text?.lowercased(), !raw.isEmpty else { return nil }
    if raw.contains("no markdown") || raw.contains("without markdown") || raw.contains("plain text") || raw.contains("plain-text") {
      return .plainText
    }
    if raw.contains("markdown") {
      return .markdown
    }
    return nil
  }
}

// MARK: - Attributed String Semantic Keys

extension NSAttributedString.Key {
  static let draftBlockStyle = NSAttributedString.Key("FineTextDraftBlockStyle")
  static let draftBold = NSAttributedString.Key("FineTextDraftBold")
  static let draftItalic = NSAttributedString.Key("FineTextDraftItalic")
  static let draftInlineCode = NSAttributedString.Key("FineTextDraftInlineCode")
}

// MARK: - Bidirectional Markdown <-> Rich Text Codec

/// Converts canonical Markdown into styled AppKit rich text (with no raw syntax shown) and back,
/// plus clean plain text for plain-text publishing destinations and list previews.
enum DraftMarkdown {
  struct InlineStyle: Equatable, Sendable {
    var isBold = false
    var isItalic = false
    var isUnderline = false
    var isStrikethrough = false
    var isInlineCode = false
    var linkURL: String?

    var isPlain: Bool {
      !isBold && !isItalic && !isUnderline && !isStrikethrough && !isInlineCode && linkURL == nil
    }
  }

  struct InlineRun: Equatable, Sendable {
    var text: String
    var style: InlineStyle
  }

  struct ParsedLine: Equatable, Sendable {
    var blockStyle: DraftBlockStyle
    var runs: [InlineRun]
  }

  // MARK: - Attribute Construction

  static func paragraphStyle(for block: DraftBlockStyle) -> NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    switch block {
    case .body:
      style.lineSpacing = 6
      style.paragraphSpacing = 6
    case .heading1:
      style.lineSpacing = 5
      style.paragraphSpacingBefore = 10
      style.paragraphSpacing = 6
    case .heading2:
      style.lineSpacing = 5
      style.paragraphSpacingBefore = 8
      style.paragraphSpacing = 5
    case .heading3:
      style.lineSpacing = 5
      style.paragraphSpacingBefore = 6
      style.paragraphSpacing = 4
    case .bulletList:
      style.firstLineHeadIndent = 22
      style.headIndent = 22
      style.lineSpacing = 5
      style.paragraphSpacing = 4
    case .numberedList:
      style.firstLineHeadIndent = 26
      style.headIndent = 26
      style.lineSpacing = 5
      style.paragraphSpacing = 4
    case .blockquote:
      style.firstLineHeadIndent = 18
      style.headIndent = 18
      style.lineSpacing = 6
      style.paragraphSpacing = 6
    case .codeBlock:
      style.firstLineHeadIndent = 12
      style.headIndent = 12
      style.tailIndent = -12
      style.lineSpacing = 4
      style.paragraphSpacing = 2
    }
    return style
  }

  static func baseFontSize(for block: DraftBlockStyle) -> CGFloat {
    let size: CGFloat = switch block {
    case .body, .bulletList, .numberedList, .blockquote: 16
    case .heading1: 26
    case .heading2: 21
    case .heading3: 18
    case .codeBlock: 14
    }
    #if os(macOS)
    return size
    #else
    // One point larger for reading at arm's length, then the user's text size.
    return UIFontMetrics.default.scaledValue(for: size + 1)
    #endif
  }

  static func baseFontWeight(for block: DraftBlockStyle) -> DraftFont.Weight {
    switch block {
    case .heading1: .bold
    case .heading2, .heading3: .semibold
    case .body, .bulletList, .numberedList, .blockquote, .codeBlock: .regular
    }
  }

  static func font(for block: DraftBlockStyle, style: InlineStyle) -> DraftFont {
    let size = baseFontSize(for: block)
    if block == .codeBlock || style.isInlineCode {
      let monoSize = block == .codeBlock ? size : max(13, size - 1.5)
      let weight: DraftFont.Weight = style.isBold ? .semibold : .regular
      return DraftFont.monospacedSystemFont(ofSize: monoSize, weight: weight)
    }

    let weight: DraftFont.Weight
    if style.isBold {
      weight = .bold
    } else {
      weight = baseFontWeight(for: block)
    }

    let base = DraftFont.systemFont(ofSize: size, weight: weight)
    if style.isItalic || block == .blockquote {
      #if os(macOS)
      let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic))
      if let italic = NSFont(descriptor: descriptor, size: size) {
        return italic
      }
      #else
      if let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.traitItalic)) {
        return UIFont(descriptor: descriptor, size: size)
      }
      #endif
    }
    return base
  }

  static func attributes(for block: DraftBlockStyle, style: InlineStyle = InlineStyle()) -> [NSAttributedString.Key: Any] {
    #if os(macOS)
    let accent = NSColor.controlAccentColor, label = NSColor.labelColor, secondary = NSColor.secondaryLabelColor
    #else
    let accent = UIColor.tintColor, label = UIColor.label, secondary = UIColor.secondaryLabel
    #endif
    var attrs: [NSAttributedString.Key: Any] = [
      .font: font(for: block, style: style),
      .paragraphStyle: paragraphStyle(for: block),
      .draftBlockStyle: block.rawValue,
    ]

    if style.isBold { attrs[.draftBold] = true }
    if style.isItalic { attrs[.draftItalic] = true }
    if style.isInlineCode { attrs[.draftInlineCode] = true }

    if style.isUnderline || style.linkURL != nil {
      attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
    }
    if style.isStrikethrough {
      attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
    }

    if let rawURL = style.linkURL, !rawURL.isEmpty {
      attrs[.foregroundColor] = accent
      if let url = normalizedURL(from: rawURL) {
        attrs[.link] = url
      } else {
        attrs[.link] = rawURL
      }
    } else if block == .blockquote {
      attrs[.foregroundColor] = secondary
    } else {
      attrs[.foregroundColor] = label
    }

    if style.isInlineCode && block != .codeBlock {
      attrs[.backgroundColor] = label.withAlphaComponent(0.08)
    }

    return attrs
  }

  static func normalizedURL(from raw: String) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let url = URL(string: trimmed), let scheme = url.scheme, !scheme.isEmpty {
      return url
    }
    if trimmed.contains(".") && !trimmed.contains(" ") {
      return URL(string: "https://\(trimmed)")
    }
    return URL(string: trimmed)
  }

  static func blockStyle(in attributes: [NSAttributedString.Key: Any]) -> DraftBlockStyle {
    if let raw = attributes[.draftBlockStyle] as? String, let style = DraftBlockStyle(rawValue: raw) {
      return style
    }
    return .body
  }

  static func inlineStyle(in attributes: [NSAttributedString.Key: Any]) -> InlineStyle {
    let isBold = (attributes[.draftBold] as? Bool) ?? false
    let isItalic = (attributes[.draftItalic] as? Bool) ?? false
    let isInlineCode = (attributes[.draftInlineCode] as? Bool) ?? false
    let hasLink: String? = {
      if let url = attributes[.link] as? URL { return url.absoluteString }
      if let str = attributes[.link] as? String, !str.isEmpty { return str }
      return nil
    }()
    let underlineRaw = (attributes[.underlineStyle] as? Int) ?? 0
    // Links visually carry an underline; keep explicit underline separate when not just a link.
    let isUnderline = underlineRaw != 0 && hasLink == nil
    let isStrikethrough = ((attributes[.strikethroughStyle] as? Int) ?? 0) != 0

    return InlineStyle(
      isBold: isBold,
      isItalic: isItalic,
      isUnderline: isUnderline,
      isStrikethrough: isStrikethrough,
      isInlineCode: isInlineCode,
      linkURL: hasLink
    )
  }

  // MARK: - Markdown -> AST / NSAttributedString / Plain Text

  /// Parses canonical Markdown into structured lines without exposing raw syntax characters.
  static func parseMarkdown(_ markdown: String) -> [ParsedLine] {
    let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    let rawLines = normalized.components(separatedBy: "\n")
    var result: [ParsedLine] = []
    var inCodeBlock = false

    for line in rawLines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") {
        inCodeBlock.toggle()
        continue
      }

      if inCodeBlock {
        result.append(ParsedLine(blockStyle: .codeBlock, runs: [InlineRun(text: line, style: InlineStyle())]))
        continue
      }

      let (block, content) = stripBlockPrefix(from: line)
      let runs = parseInline(content, inherited: InlineStyle())
      result.append(ParsedLine(blockStyle: block, runs: runs))
    }

    return result
  }

  /// Renders canonical Markdown as a rich `NSMutableAttributedString` without Markdown syntax.
  static func attributedString(fromMarkdown markdown: String) -> NSMutableAttributedString {
    guard !markdown.isEmpty else { return NSMutableAttributedString() }
    let lines = parseMarkdown(markdown)
    let output = NSMutableAttributedString()

    for (index, line) in lines.enumerated() {
      let baseAttrs = attributes(for: line.blockStyle)
      if line.runs.isEmpty || (line.runs.count == 1 && line.runs[0].text.isEmpty) {
        if index < lines.count - 1 {
          output.append(NSAttributedString(string: "\n", attributes: baseAttrs))
        }
      } else {
        for run in line.runs where !run.text.isEmpty {
          let runAttrs = attributes(for: line.blockStyle, style: run.style)
          output.append(NSAttributedString(string: run.text, attributes: runAttrs))
        }
        if index < lines.count - 1 {
          output.append(NSAttributedString(string: "\n", attributes: baseAttrs))
        }
      }
    }

    return output
  }

  #if os(macOS)
  /// Renders canonical Markdown as a SwiftUI `AttributedString` for read-only draft previews.
  static func swiftUIAttributedString(fromMarkdown markdown: String) -> AttributedString {
    let lines = parseMarkdown(markdown)
    let output = NSMutableAttributedString()
    var listCounter = 0

    for (index, line) in lines.enumerated() {
      if line.blockStyle == .numberedList {
        listCounter += 1
      } else {
        listCounter = 0
      }

      let baseAttrs = attributes(for: line.blockStyle)
      switch line.blockStyle {
      case .bulletList:
        output.append(NSAttributedString(string: "• ", attributes: baseAttrs))
      case .numberedList:
        output.append(NSAttributedString(string: "\(listCounter). ", attributes: baseAttrs))
      case .blockquote:
        output.append(NSAttributedString(string: "│ ", attributes: baseAttrs))
      default:
        break
      }

      for run in line.runs where !run.text.isEmpty {
        output.append(NSAttributedString(string: run.text, attributes: attributes(for: line.blockStyle, style: run.style)))
      }

      if index < lines.count - 1 {
        output.append(NSAttributedString(string: "\n", attributes: baseAttrs))
      }
    }

    return (try? AttributedString(output, including: \.appKit)) ?? AttributedString(plainText(fromMarkdown: markdown))
  }

  #endif

  /// Converts Markdown to clean plain text suitable for plain-text social platforms, counts, and previews.
  static func plainText(fromMarkdown markdown: String) -> String {
    guard !markdown.isEmpty else { return "" }
    let lines = parseMarkdown(markdown)
    var out: [String] = []
    var numberedCounter = 0

    for line in lines {
      if line.blockStyle == .numberedList {
        numberedCounter += 1
      } else {
        numberedCounter = 0
      }

      let body = line.runs.map { run -> String in
        if let url = run.style.linkURL, !url.isEmpty {
          let label = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
          if label.isEmpty || label == url || label == url.replacingOccurrences(of: "https://", with: "") {
            return url
          }
          return "\(run.text) (\(url))"
        }
        return run.text
      }.joined()

      switch line.blockStyle {
      case .bulletList:
        out.append(body.isEmpty ? "" : "• \(body)")
      case .numberedList:
        out.append(body.isEmpty ? "" : "\(numberedCounter). \(body)")
      case .body, .heading1, .heading2, .heading3, .blockquote, .codeBlock:
        out.append(body)
      }
    }

    return out.joined(separator: "\n")
  }

  /// Detects whether a pasted/loaded string contains Markdown syntax that should auto-convert to rich text.
  static func containsMarkdownSyntax(_ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") { return true }
      let (block, _) = stripBlockPrefix(from: line)
      if block != .body { return true }
    }
    let parsed = parseMarkdown(text)
    for line in parsed {
      if line.runs.contains(where: { !$0.style.isPlain }) {
        return true
      }
    }
    return false
  }

  // MARK: - NSAttributedString -> Canonical Markdown

  /// Serializes rich editor text back into canonical Markdown for storage and downstream flows.
  static func markdown(from attributed: NSAttributedString) -> String {
    let nsString = attributed.string as NSString
    guard nsString.length > 0 else { return "" }

    struct LineSegment {
      let block: DraftBlockStyle
      let range: NSRange
    }

    var segments: [LineSegment] = []
    var cursor = 0
    while cursor <= nsString.length {
      let lineRange = nsString.lineRange(for: NSRange(location: min(cursor, nsString.length), length: 0))
      var contentRange = lineRange
      if contentRange.length > 0 {
        let lastChar = nsString.character(at: NSMaxRange(contentRange) - 1)
        if lastChar == 0x0A { // \n
          contentRange.length -= 1
        }
      }

      let probeIndex: Int? = {
        if contentRange.length > 0 { return contentRange.location }
        if lineRange.length > 0 { return lineRange.location }
        return nil
      }()

      let block: DraftBlockStyle
      if let idx = probeIndex, idx < attributed.length {
        block = blockStyle(in: attributed.attributes(at: idx, effectiveRange: nil))
      } else {
        block = .body
      }

      segments.append(LineSegment(block: block, range: contentRange))

      let nextCursor = NSMaxRange(lineRange)
      if nextCursor == nsString.length {
        if lineRange.length > 0 && nsString.character(at: nsString.length - 1) == 0x0A {
          // Preserve trailing newline as a trailing empty line.
          let trailingBlock = attributed.length > 0
            ? blockStyle(in: attributed.attributes(at: attributed.length - 1, effectiveRange: nil))
            : .body
          segments.append(LineSegment(block: trailingBlock == .body ? .body : .body, range: NSRange(location: nsString.length, length: 0)))
        }
        break
      }
      if nextCursor <= cursor { break }
      cursor = nextCursor
    }

    var outputLines: [String] = []
    var index = 0
    var numberedCounter = 0

    while index < segments.count {
      let segment = segments[index]

      if segment.block == .codeBlock {
        numberedCounter = 0
        outputLines.append("```")
        while index < segments.count && segments[index].block == .codeBlock {
          outputLines.append(nsString.substring(with: segments[index].range))
          index += 1
        }
        outputLines.append("```")
        continue
      }

      if segment.block == .numberedList {
        numberedCounter += 1
      } else {
        numberedCounter = 0
      }

      let inlineMarkdown = serializeInline(in: attributed, range: segment.range)
      let prefix: String = switch segment.block {
      case .body, .codeBlock: ""
      case .heading1: "# "
      case .heading2: "## "
      case .heading3: "### "
      case .bulletList: "- "
      case .numberedList: "\(numberedCounter). "
      case .blockquote: "> "
      }

      if inlineMarkdown.isEmpty && segment.block == .body {
        outputLines.append("")
      } else if inlineMarkdown.isEmpty {
        outputLines.append(prefix.trimmingCharacters(in: .whitespaces))
      } else {
        outputLines.append(prefix + inlineMarkdown)
      }
      index += 1
    }

    return outputLines.joined(separator: "\n")
  }

  private static func serializeInline(in attributed: NSAttributedString, range: NSRange) -> String {
    guard range.length > 0 else { return "" }
    let nsString = attributed.string as NSString
    var mergedRuns: [InlineRun] = []

    attributed.enumerateAttributes(in: range, options: []) { attrs, subRange, _ in
      let text = nsString.substring(with: subRange)
      guard !text.isEmpty else { return }
      let style = inlineStyle(in: attrs)
      if let last = mergedRuns.last, last.style == style {
        mergedRuns[mergedRuns.count - 1].text += text
      } else {
        mergedRuns.append(InlineRun(text: text, style: style))
      }
    }

    return mergedRuns.map(serializeRun).joined()
  }

  private static func serializeRun(_ run: InlineRun) -> String {
    guard !run.text.isEmpty else { return "" }
    let style = run.style
    if style.isPlain { return run.text }

    // Keep boundary whitespace outside emphasis markers so serialized Markdown remains valid.
    let leadingCount = run.text.prefix(while: { $0 == " " || $0 == "\t" }).count
    let trailingCount = run.text.reversed().prefix(while: { $0 == " " || $0 == "\t" }).count
    if leadingCount + trailingCount >= run.text.count {
      return run.text
    }

    let leading = String(run.text.prefix(leadingCount))
    let trailing = String(run.text.suffix(trailingCount))
    let startIdx = run.text.index(run.text.startIndex, offsetBy: leadingCount)
    let endIdx = run.text.index(run.text.endIndex, offsetBy: -trailingCount)
    var core = String(run.text[startIdx..<endIdx])

    if style.isInlineCode {
      let fence = core.contains("`") ? "``" : "`"
      let pad = (core.hasPrefix("`") || core.hasSuffix("`")) ? " " : ""
      core = "\(fence)\(pad)\(core)\(pad)\(fence)"
    } else {
      if style.isBold && style.isItalic {
        core = "***\(core)***"
      } else if style.isBold {
        core = "**\(core)**"
      } else if style.isItalic {
        core = "*\(core)*"
      }
      if style.isStrikethrough {
        core = "~~\(core)~~"
      }
      if style.isUnderline {
        core = "<u>\(core)</u>"
      }
    }

    if let url = style.linkURL, !url.isEmpty {
      core = "[\(core)](\(url))"
    }

    return leading + core + trailing
  }

  // MARK: - Typing Triggers

  /// The block a line becomes once its typed prefix is complete, such as `## `.
  static func blockTrigger(_ prefix: String) -> DraftBlockStyle? {
    switch prefix {
    case "# ": return .heading1
    case "## ": return .heading2
    case "### ": return .heading3
    case "- ", "* ", "+ ": return .bulletList
    case "> ": return .blockquote
    case "``` ": return .codeBlock
    default:
      // Numbered list: "1. ", "2. ", etc.
      guard prefix.hasSuffix(". ") else { return nil }
      let digits = prefix.dropLast(2)
      return !digits.isEmpty && digits.count <= 4 && digits.allSatisfy { $0.isASCII && $0.isNumber } ? .numberedList : nil
    }
  }

  struct InlineTrigger {
    /// UTF-16 length of the typed Markdown to replace.
    let length: Int
    let text: String
    let style: InlineStyle
  }

  /// Markdown emphasis, code or a link completed by the last typed character.
  static func inlineTrigger(_ prefix: String) -> InlineTrigger? {
    let pattern: String
    var style = InlineStyle()
    if prefix.hasSuffix(")") {
      guard let found = trailing(#"\[([^\[\]\n]+)\]\(([^\s()\n]+)\)$"#, in: prefix) else { return nil }
      style.linkURL = found[2]
      return InlineTrigger(length: found[0].utf16.count, text: found[1], style: style)
    } else if prefix.hasSuffix("`") {
      pattern = #"`([^`\n]+)`$"#
      style.isInlineCode = true
    } else if prefix.hasSuffix("***") {
      pattern = #"\*\*\*([^\s*\n](?:[^*\n]*[^\s*\n])?)\*\*\*$"#
      style.isBold = true
      style.isItalic = true
    } else if prefix.hasSuffix("**") {
      pattern = #"(?<!\*)\*\*([^\s*\n](?:[^*\n]*[^\s*\n])?)\*\*$"#
      style.isBold = true
    } else if prefix.hasSuffix("__") {
      pattern = #"(?<![\p{L}\p{N}_])__([^\s_\n](?:[^_\n]*[^\s_\n])?)__$"#
      style.isBold = true
    } else if prefix.hasSuffix("~~") {
      pattern = #"~~([^\s~\n](?:[^~\n]*[^\s~\n])?)~~$"#
      style.isStrikethrough = true
    } else if prefix.hasSuffix("*") {
      // The opening * must not follow another *, so **bold* doesn't trigger early.
      pattern = #"(?<!\*)\*([^\s*\n](?:[^*\n]*[^\s*\n])?)\*$"#
      style.isItalic = true
    } else if prefix.hasSuffix("_") {
      // A word boundary before the opening _ leaves snake_case_ untouched.
      pattern = #"(?<![\p{L}\p{N}_])_([^\s_\n](?:[^_\n]*[^\s_\n])?)_$"#
      style.isItalic = true
    } else {
      return nil
    }
    guard let found = trailing(pattern, in: prefix) else { return nil }
    return InlineTrigger(length: found[0].utf16.count, text: found[1], style: style)
  }

  private static func trailing(_ pattern: String, in text: String) -> [String]? {
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (0..<hit.numberOfRanges).map { Range(hit.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
  }

  // MARK: - Block & Inline Parsing Helpers

  static func stripBlockPrefix(from line: String) -> (DraftBlockStyle, String) {
    if line.hasPrefix("### ") {
      return (.heading3, String(line.dropFirst(4)))
    }
    if line.hasPrefix("## ") {
      return (.heading2, String(line.dropFirst(3)))
    }
    if line.hasPrefix("# ") {
      return (.heading1, String(line.dropFirst(2)))
    }
    if line.hasPrefix("> ") {
      return (.blockquote, String(line.dropFirst(2)))
    }
    if line == ">" {
      return (.blockquote, "")
    }
    if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
      return (.bulletList, String(line.dropFirst(2)))
    }

    // Numbered list: 1. , 2. , 10. ...
    var idx = line.startIndex
    var digits = 0
    while idx < line.endIndex && line[idx].isASCII && line[idx].isNumber {
      digits += 1
      idx = line.index(after: idx)
    }
    if digits > 0 && digits <= 4 && idx < line.endIndex && line[idx] == "." {
      let afterDot = line.index(after: idx)
      if afterDot < line.endIndex && line[afterDot] == " " {
        return (.numberedList, String(line[line.index(after: afterDot)...]))
      }
    }

    return (.body, line)
  }

  private static func parseInline(_ input: String, inherited: InlineStyle) -> [InlineRun] {
    var runs: [InlineRun] = []
    var buffer = ""
    let chars = Array(input)
    let count = chars.count
    var i = 0

    func flushBuffer() {
      guard !buffer.isEmpty else { return }
      appendRun(InlineRun(text: buffer, style: inherited), to: &runs)
      buffer = ""
    }

    func isWordChar(_ c: Character?) -> Bool {
      guard let c else { return false }
      return c.isLetter || c.isNumber
    }

    while i < count {
      // Backslash escape for punctuation
      if chars[i] == "\\", i + 1 < count, "*_`~[]()\\<>".contains(chars[i + 1]) {
        buffer.append(chars[i + 1])
        i += 2
        continue
      }

      // Inline code: `...` or ``...``
      if chars[i] == "`" {
        var tickCount = 1
        while i + tickCount < count && chars[i + tickCount] == "`" { tickCount += 1 }
        if let close = findSequence(Array(repeating: "`", count: tickCount), in: chars, from: i + tickCount) {
          let raw = String(chars[(i + tickCount)..<close])
          if !raw.isEmpty {
            flushBuffer()
            var codeStyle = inherited
            codeStyle.isInlineCode = true
            let trimmed = (tickCount > 1 && raw.hasPrefix(" ") && raw.hasSuffix(" ") && raw.count >= 2)
              ? String(raw.dropFirst().dropLast()) : raw
            appendRun(InlineRun(text: trimmed, style: codeStyle), to: &runs)
            i = close + tickCount
            continue
          }
        }
      }

      // Link: [label](url)
      if chars[i] == "[", let closeBracket = findMatchingBracket(in: chars, from: i + 1),
         closeBracket + 1 < count, chars[closeBracket + 1] == "(",
         let closeParen = findClosingParen(in: chars, from: closeBracket + 2) {
        let label = String(chars[(i + 1)..<closeBracket])
        let url = String(chars[(closeBracket + 2)..<closeParen]).trimmingCharacters(in: .whitespaces)
        if !label.isEmpty && !url.isEmpty && !url.contains(where: \.isWhitespace) {
          flushBuffer()
          var linkStyle = inherited
          linkStyle.linkURL = url
          let inner = parseInline(label, inherited: linkStyle)
          for r in inner { appendRun(r, to: &runs) }
          i = closeParen + 1
          continue
        }
      }

      // Underline: <u>...</u>
      if matchesLiteral(["<", "u", ">"], in: chars, at: i),
         let close = findSequence(["<", "/", "u", ">"], in: chars, from: i + 3) {
        let content = String(chars[(i + 3)..<close])
        if !content.isEmpty {
          flushBuffer()
          var uStyle = inherited
          uStyle.isUnderline = true
          for r in parseInline(content, inherited: uStyle) { appendRun(r, to: &runs) }
          i = close + 4
          continue
        }
      }

      // Bold + Italic: ***...*** or ___...___
      if i + 2 < count,
         (chars[i] == "*" && chars[i + 1] == "*" && chars[i + 2] == "*")
          || (chars[i] == "_" && chars[i + 1] == "_" && chars[i + 2] == "_" && !isWordChar(i > 0 ? chars[i - 1] : nil)) {
        let delim: [Character] = [chars[i], chars[i], chars[i]]
        if i + 3 < count, !chars[i + 3].isWhitespace,
           let close = findClosingDelimiter(delim, in: chars, from: i + 3, requireWordBoundaryAfter: chars[i] == "_") {
          let content = String(chars[(i + 3)..<close])
          if !content.isEmpty {
            flushBuffer()
            var biStyle = inherited
            biStyle.isBold = true
            biStyle.isItalic = true
            for r in parseInline(content, inherited: biStyle) { appendRun(r, to: &runs) }
            i = close + 3
            continue
          }
        }
      }

      // Bold: **...** or __...__
      if i + 1 < count,
         (chars[i] == "*" && chars[i + 1] == "*")
          || (chars[i] == "_" && chars[i + 1] == "_" && !isWordChar(i > 0 ? chars[i - 1] : nil)) {
        let delim: [Character] = [chars[i], chars[i]]
        if i + 2 < count, !chars[i + 2].isWhitespace,
           let close = findClosingDelimiter(delim, in: chars, from: i + 2, requireWordBoundaryAfter: chars[i] == "_") {
          let content = String(chars[(i + 2)..<close])
          if !content.isEmpty {
            flushBuffer()
            var bStyle = inherited
            bStyle.isBold = true
            for r in parseInline(content, inherited: bStyle) { appendRun(r, to: &runs) }
            i = close + 2
            continue
          }
        }
      }

      // Strikethrough: ~~...~~
      if i + 1 < count, chars[i] == "~" && chars[i + 1] == "~" {
        let delim: [Character] = ["~", "~"]
        if i + 2 < count, !chars[i + 2].isWhitespace,
           let close = findClosingDelimiter(delim, in: chars, from: i + 2, requireWordBoundaryAfter: false) {
          let content = String(chars[(i + 2)..<close])
          if !content.isEmpty {
            flushBuffer()
            var sStyle = inherited
            sStyle.isStrikethrough = true
            for r in parseInline(content, inherited: sStyle) { appendRun(r, to: &runs) }
            i = close + 2
            continue
          }
        }
      }

      // Italic: *...* or _..._
      if chars[i] == "*" || (chars[i] == "_" && !isWordChar(i > 0 ? chars[i - 1] : nil)) {
        let delim: [Character] = [chars[i]]
        if i + 1 < count, !chars[i + 1].isWhitespace, chars[i + 1] != chars[i],
           let close = findClosingDelimiter(delim, in: chars, from: i + 1, requireWordBoundaryAfter: chars[i] == "_") {
          let content = String(chars[(i + 1)..<close])
          if !content.isEmpty {
            flushBuffer()
            var iStyle = inherited
            iStyle.isItalic = true
            for r in parseInline(content, inherited: iStyle) { appendRun(r, to: &runs) }
            i = close + 1
            continue
          }
        }
      }

      buffer.append(chars[i])
      i += 1
    }

    flushBuffer()
    return runs
  }

  private static func appendRun(_ run: InlineRun, to runs: inout [InlineRun]) {
    guard !run.text.isEmpty else { return }
    if let last = runs.last, last.style == run.style {
      runs[runs.count - 1].text += run.text
    } else {
      runs.append(run)
    }
  }

  private static func matchesLiteral(_ needle: [Character], in haystack: [Character], at index: Int) -> Bool {
    guard index + needle.count <= haystack.count else { return false }
    for offset in 0..<needle.count where haystack[index + offset] != needle[offset] {
      return false
    }
    return true
  }

  private static func findSequence(_ needle: [Character], in haystack: [Character], from start: Int) -> Int? {
    guard needle.count > 0, start + needle.count <= haystack.count else { return nil }
    for idx in start...(haystack.count - needle.count) {
      if matchesLiteral(needle, in: haystack, at: idx) { return idx }
    }
    return nil
  }

  private static func findClosingDelimiter(
    _ delim: [Character],
    in chars: [Character],
    from start: Int,
    requireWordBoundaryAfter: Bool
  ) -> Int? {
    let dLen = delim.count
    guard start + dLen <= chars.count else { return nil }
    var idx = start
    while idx + dLen <= chars.count {
      if matchesLiteral(delim, in: chars, at: idx) {
        let prev = chars[idx - 1]
        let afterIdx = idx + dLen
        let nextChar: Character? = afterIdx < chars.count ? chars[afterIdx] : nil
        // Closing delimiter must not immediately follow whitespace.
        let validPrev = !prev.isWhitespace
        // For single * or _, don't accidentally match the first char of ** or __.
        let notPartOfLonger = dLen > 1 || nextChar != delim[0]
        let validNext = !requireWordBoundaryAfter || nextChar.map { !($0.isLetter || $0.isNumber) } ?? true
        if validPrev && notPartOfLonger && validNext {
          return idx
        }
      }
      idx += 1
    }
    return nil
  }

  private static func findMatchingBracket(in chars: [Character], from start: Int) -> Int? {
    var depth = 0
    for idx in start..<chars.count {
      if chars[idx] == "[" { depth += 1 }
      else if chars[idx] == "]" {
        if depth == 0 { return idx }
        depth -= 1
      }
    }
    return nil
  }

  private static func findClosingParen(in chars: [Character], from start: Int) -> Int? {
    var depth = 0
    for idx in start..<chars.count {
      if chars[idx] == "(" { depth += 1 }
      else if chars[idx] == ")" {
        if depth == 0 { return idx }
        depth -= 1
      }
    }
    return nil
  }
}
