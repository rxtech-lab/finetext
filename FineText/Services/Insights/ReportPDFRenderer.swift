import CoreGraphics
import CoreText
import Foundation

/// Immutable snapshot of a generated report for local PDF rendering.
struct ReportPDFDocument: Sendable {
  enum Kind: String, Sendable {
    case post = "POST PERFORMANCE REPORT"
    case draft = "DRAFT PERFORMANCE REPORT"
    case comparison = "INSIGHTS ANALYSIS REPORT"

    var badgeLabel: String {
      switch self {
      case .post: "POST REPORT"
      case .draft: "DRAFT REPORT"
      case .comparison: "INSIGHTS REPORT"
      }
    }
  }

  struct Revision: Sendable {
    let workflowName: String
    let stepTitle: String?
    let currentInstruction: String?
    let suggestedInstruction: String
    let appliedVersionNumber: Int?
  }

  let kind: Kind
  let title: String
  let headline: String
  let summary: String
  let scopeSummary: String
  let modelName: String
  let writtenAt: Date
  let caveatText: String
  let strengths: [PostProblem]
  let problems: [PostProblem]
  let suggestions: [PostSuggestion]
  let spec: AgentUISpec?
  let comparisons: [InsightGroupComparison]
  let comparablePostCount: Int
  let excludedPostCount: Int
  let exclusionReasons: [InsightExclusionReason]
  let revision: Revision?

  init(
    kind: Kind,
    title: String,
    headline: String,
    summary: String,
    scopeSummary: String,
    modelName: String,
    writtenAt: Date,
    caveatText: String,
    strengths: [PostProblem],
    problems: [PostProblem],
    suggestions: [PostSuggestion],
    spec: AgentUISpec?,
    comparisons: [InsightGroupComparison],
    comparablePostCount: Int,
    excludedPostCount: Int,
    exclusionReasons: [InsightExclusionReason],
    revision: Revision?
  ) {
    self.kind = kind
    self.title = title
    self.headline = headline
    self.summary = summary
    self.scopeSummary = scopeSummary
    self.modelName = modelName
    self.writtenAt = writtenAt
    self.caveatText = caveatText
    self.strengths = strengths
    self.problems = problems
    self.suggestions = suggestions
    self.spec = spec
    self.comparisons = comparisons
    self.comparablePostCount = comparablePostCount
    self.excludedPostCount = excludedPostCount
    self.exclusionReasons = exclusionReasons
    self.revision = revision
  }

  @MainActor init(report: InsightReport, titleOverride: String? = nil) {
    let saved = report.dashboard
    let resolvedKind: Kind = if report.isDraftReport {
      .draft
    } else if report.postID != nil {
      .post
    } else {
      .comparison
    }
    let rawTitle = (titleOverride?.trimmed.isEmpty == false ? titleOverride!.trimmed : nil)
      ?? (report.question.trimmed.isEmpty ? nil : report.question.trimmed)
      ?? (saved?.title.trimmed.isEmpty == false ? saved!.title.trimmed : nil)
      ?? "Performance Report"
    self.kind = resolvedKind
    self.title = rawTitle
    self.headline = (saved?.answer.trimmed.isEmpty == false ? saved!.answer.trimmed : nil)
      ?? report.findingHeadline.trimmed
    self.summary = report.findingDetails.trimmed
    self.scopeSummary = report.scopeSummary.trimmed
    self.modelName = report.modelName.trimmed.isEmpty ? "FineText Agent" : report.modelName.trimmed
    self.writtenAt = report.lastWrittenAt
    self.caveatText = report.caveatText.trimmed
    self.strengths = saved?.strengths ?? []
    self.problems = saved?.problems ?? []
    self.suggestions = saved?.suggestions ?? []
    self.spec = saved?.spec
    self.comparisons = report.comparisons
    self.comparablePostCount = report.comparablePostCount
    self.excludedPostCount = report.excludedPostCount
    self.exclusionReasons = report.exclusionReasons
    if report.hasSuggestedRevision, let suggested = report.newInstruction {
      self.revision = Revision(
        workflowName: report.suggestedWorkflowName ?? "Flow",
        stepTitle: report.suggestedStepTitle,
        currentInstruction: report.oldInstruction,
        suggestedInstruction: suggested,
        appliedVersionNumber: report.appliedVersionNumber
      )
    } else {
      self.revision = nil
    }
  }

  /// Safe, human-readable filename ending in `.pdf`.
  var suggestedFilename: String {
    let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
      .union(.newlines)
      .union(.controlCharacters)
    let cleaned = title
      .components(separatedBy: forbidden)
      .joined(separator: " ")
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    let stem = String(cleaned.prefix(56)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    let base = stem.isEmpty ? "FineText" : stem
    if base.localizedCaseInsensitiveContains("report") {
      return "\(base).pdf"
    }
    return "\(base) Report.pdf"
  }
}

/// Renders a `ReportPDFDocument` locally into a multi-page vector PDF styled like a green editorial paper.
enum ReportPDFRenderer {
  enum RenderError: LocalizedError {
    case contextCreationFailed

    var errorDescription: String? {
      "Couldn’t create the PDF document."
    }
  }

  // US Letter (8.5 x 11 in) at 72 dpi.
  static let pageWidth: CGFloat = 612
  static let pageHeight: CGFloat = 792
  private static let marginX: CGFloat = 46
  private static let contentWidth: CGFloat = pageWidth - marginX * 2
  private static let footerRuleY: CGFloat = pageHeight - 44
  private static let maxContentY: CGFloat = pageHeight - 58

  /// Generates vector PDF bytes locally on device.
  static func render(_ document: ReportPDFDocument) throws -> Data {
    let first = try renderPass(document, totalPages: 1)
    if first.pageCount <= 1 {
      return first.data
    }
    let final = try renderPass(document, totalPages: first.pageCount)
    return final.data
  }

  private static func renderPass(_ document: ReportPDFDocument, totalPages: Int) throws -> (data: Data, pageCount: Int) {
    let output = NSMutableData()
    var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
    guard let consumer = CGDataConsumer(data: output as CFMutableData) else {
      throw RenderError.contextCreationFailed
    }
    let metadata: [CFString: Any] = [
      kCGPDFContextTitle: document.title,
      kCGPDFContextAuthor: document.modelName,
      kCGPDFContextCreator: "FineText",
      kCGPDFContextSubject: document.scopeSummary.isEmpty ? document.kind.rawValue : document.scopeSummary,
    ]
    guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, metadata as CFDictionary) else {
      throw RenderError.contextCreationFailed
    }

    var canvas = PaperCanvas(context: context, document: document, totalPages: totalPages)
    canvas.beginFirstPage()
    canvas.drawDocument()
    canvas.finishCurrentPage()
    context.closePDF()

    return (output as Data, canvas.pageNumber)
  }
}

// MARK: - Green Paper Theme Palette & Typography

private enum PaperTheme {
  // Paper & surfaces
  static let paper = rgb(0.980, 0.984, 0.973)          // #FAFBF8 warm botanical paper
  static let surface = rgb(1.0, 1.0, 1.0)              // #FFFFFF crisp card paper
  static let sageTint = rgb(0.933, 0.961, 0.941)       // #EEF5F0 soft sage wash
  static let mintWash = rgb(0.961, 0.978, 0.966)       // #F5F9F6 subtle zebra wash
  static let badgeFill = rgb(0.890, 0.945, 0.908)      // #E3F1E7 pill fill
  static let border = rgb(0.808, 0.875, 0.827)         // #CEDFD3 hairline sage border
  static let borderStrong = rgb(0.686, 0.796, 0.722)   // #AFCBB8 stronger rule

  // Forest greens
  static let forest = rgb(0.106, 0.263, 0.196)         // #1B4332 deep forest
  static let pine = rgb(0.176, 0.416, 0.310)           // #2D6A4F emerald pine
  static let leaf = rgb(0.251, 0.569, 0.424)           // #40916C botanical medium green
  static let sageBar = rgb(0.416, 0.635, 0.522)        // #6AA285 secondary comparison bar
  static let track = rgb(0.898, 0.941, 0.912)          // #E5F0E9 chart bar track

  // Inks
  static let ink = rgb(0.118, 0.161, 0.137)            // #1E2923 charcoal forest ink
  static let inkSecondary = rgb(0.278, 0.349, 0.310)   // #47594F slate-green body ink
  static let inkMuted = rgb(0.369, 0.451, 0.404)       // #5E7367 muted captions & axes

  // Semantic accents harmonized with botanical paper
  static let caution = rgb(0.678, 0.388, 0.125)        // #AD6320 warm amber-ochre
  static let cautionFill = rgb(0.988, 0.953, 0.906)    // #FCF3E7 soft parchment amber
  static let cautionBorder = rgb(0.906, 0.788, 0.639)  // #E7C9A3
  static let negative = rgb(0.690, 0.220, 0.200)       // #B03833 muted crimson
  static let negativeFill = rgb(0.988, 0.933, 0.929)
  static let info = rgb(0.157, 0.404, 0.455)           // #286774 deep pine-teal
  static let infoFill = rgb(0.918, 0.957, 0.965)
  static let olive = rgb(0.267, 0.443, 0.224)          // #447139 botanical olive
  static let oliveFill = rgb(0.925, 0.957, 0.910)

  static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, a])!
  }

  static func withAlpha(_ color: CGColor, _ alpha: CGFloat) -> CGColor {
    color.copy(alpha: alpha) ?? color
  }

  static func tone(_ raw: String?) -> CGColor {
    switch raw?.lowercased() {
    case "accent": pine
    case "positive", "success": leaf
    case "negative": negative
    case "warning": caution
    case "muted": inkMuted
    default: forest
    }
  }

  // Fonts: Classic editorial pairing (Georgia serif for authority + Helvetica Neue for data clarity)
  static func serif(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> CTFont {
    let name: String = if bold {
      "Georgia-Bold"
    } else if italic {
      "Georgia-Italic"
    } else {
      "Georgia"
    }
    return CTFontCreateWithName(name as CFString, size, nil)
  }

  static func sans(_ size: CGFloat, weight: SansWeight = .regular) -> CTFont {
    let name: String = switch weight {
    case .regular: "HelveticaNeue"
    case .medium: "HelveticaNeue-Medium"
    case .bold: "HelveticaNeue-Bold"
    }
    return CTFontCreateWithName(name as CFString, size, nil)
  }

  static func mono(_ size: CGFloat) -> CTFont {
    CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
  }

  enum SansWeight { case regular, medium, bold }
}

// MARK: - Multi-Page Paper Canvas & Layout Engine

private struct PaperCanvas {
  let context: CGContext
  let document: ReportPDFDocument
  let totalPages: Int

  var pageNumber = 0
  var cursorY: CGFloat = 0
  var sectionIndex = 0

  private let pageWidth = ReportPDFRenderer.pageWidth
  private let pageHeight = ReportPDFRenderer.pageHeight
  private let marginX: CGFloat = 46
  private var contentWidth: CGFloat { pageWidth - marginX * 2 }
  private var footerRuleY: CGFloat { pageHeight - 44 }
  private var maxContentY: CGFloat { pageHeight - 58 }
  private var maxSinglePageHeight: CGFloat { maxContentY - 54 }

  // MARK: Page Lifecycle

  mutating func beginFirstPage() {
    pageNumber = 1
    context.beginPDFPage(nil)
    drawPaperSurface(isFirstPage: true)
    cursorY = 26
  }

  mutating func startNewPage() {
    finishCurrentPage()
    pageNumber += 1
    context.beginPDFPage(nil)
    drawPaperSurface(isFirstPage: false)
    cursorY = 54
  }

  func finishCurrentPage() {
    drawFooter()
    context.endPDFPage()
  }

  mutating func ensureSpace(_ needed: CGFloat) {
    if cursorY + needed > maxContentY && cursorY > 64 {
      startNewPage()
    }
  }

  private func drawPaperSurface(isFirstPage: Bool) {
    // Warm botanical paper background across full sheet.
    fillRect(CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight), color: PaperTheme.paper)

    // Top architectural forest-green header band.
    if isFirstPage {
      fillRect(CGRect(x: 0, y: 0, width: pageWidth, height: 6), color: PaperTheme.forest)
      fillRect(CGRect(x: 0, y: 6, width: pageWidth, height: 1.5), color: PaperTheme.leaf)
    } else {
      fillRect(CGRect(x: 0, y: 0, width: pageWidth, height: 3.5), color: PaperTheme.forest)

      // Running header on continuation pages.
      let leftText = truncated(document.title, maxChars: 54)
      let leftAttr = attributed(leftText, font: PaperTheme.sans(8, weight: .medium), color: PaperTheme.inkMuted)
      drawSingleLine(leftAttr, x: marginX, topY: 18)

      let rightAttr = attributed(document.kind.rawValue, font: PaperTheme.sans(7.5, weight: .bold), color: PaperTheme.pine, kern: 1.0)
      drawSingleLineRight(rightAttr, rightX: pageWidth - marginX, topY: 18.5)

      drawLine(from: CGPoint(x: marginX, y: 36), to: CGPoint(x: pageWidth - marginX, y: 36),
               color: PaperTheme.border, width: 0.6)
    }
  }

  private func drawFooter() {
    drawLine(from: CGPoint(x: marginX, y: footerRuleY), to: CGPoint(x: pageWidth - marginX, y: footerRuleY),
             color: PaperTheme.border, width: 0.6)

    // Small forest-green publication mark + colophon on left.
    fillRoundedRect(CGRect(x: marginX, y: footerRuleY + 12.5, width: 5, height: 5), radius: 1.2, color: PaperTheme.pine)
    let leftAttr = attributed("FineText  ·  Generated locally", font: PaperTheme.sans(8, weight: .regular), color: PaperTheme.inkMuted)
    drawSingleLine(leftAttr, x: marginX + 10, topY: footerRuleY + 10)

    let pageLabel = "Page \(pageNumber) of \(max(pageNumber, totalPages))"
    let rightAttr = attributed(pageLabel, font: PaperTheme.sans(8, weight: .medium), color: PaperTheme.forest)
    drawSingleLineRight(rightAttr, rightX: pageWidth - marginX, topY: footerRuleY + 10)
  }

  // MARK: Document Assembly

  mutating func drawDocument() {
    drawMasthead()
    drawExecutiveSummary()

    if let spec = document.spec {
      drawSectionHeader("Metrics & Visual Analysis")
      drawSpecElement(id: spec.root, in: spec, x: marginX, width: contentWidth)
      cursorY += 6
    }

    if !document.comparisons.isEmpty {
      drawSectionHeader(document.comparisons.first?.metricLabel ?? "Comparison Summary")
      drawComparisonsTable(document.comparisons)
    }

    if !document.strengths.isEmpty {
      drawSectionHeader("What Worked")
      for strength in document.strengths {
        drawFindingCard(strength, isStrength: true)
      }
    }

    if !document.problems.isEmpty {
      drawSectionHeader("What Held It Back")
      for problem in document.problems {
        drawFindingCard(problem, isStrength: false)
      }
    }

    if !document.suggestions.isEmpty {
      drawSectionHeader("Recommended Actions")
      for suggestion in document.suggestions {
        drawSuggestionCard(suggestion)
      }
    }

    if let revision = document.revision {
      drawSectionHeader("Suggested Flow Revision")
      drawRevisionCard(revision)
    }

    drawMethodologyNote()
  }

  // MARK: Masthead & Executive Summary

  private mutating func drawMasthead() {
    // Eyebrow line with green accent bar and date pill.
    fillRoundedRect(CGRect(x: marginX, y: cursorY + 4, width: 16, height: 3), radius: 1.5, color: PaperTheme.pine)
    let eyebrow = attributed(document.kind.rawValue, font: PaperTheme.sans(8, weight: .bold), color: PaperTheme.pine, kern: 1.3)
    drawSingleLine(eyebrow, x: marginX + 22, topY: cursorY)

    let dateBadgeText = document.writtenAt.formatted(.dateTime.month(.abbreviated).day().year()).uppercased()
    drawPillBadge(dateBadgeText, rightAlignedTo: pageWidth - marginX, topY: cursorY - 2,
                  fill: PaperTheme.badgeFill, stroke: PaperTheme.borderStrong, textColor: PaperTheme.forest)

    cursorY += 20
    drawLine(from: CGPoint(x: marginX, y: cursorY), to: CGPoint(x: pageWidth - marginX, y: cursorY),
             color: PaperTheme.border, width: 0.75)
    cursorY += 14

    // Main serif title.
    let titleAttr = attributed(document.title, font: PaperTheme.serif(21, bold: true), color: PaperTheme.forest, lineSpacing: 4)
    let titleHeight = measureText(titleAttr, width: contentWidth)
    drawWrappedText(titleAttr, in: CGRect(x: marginX, y: cursorY, width: contentWidth, height: titleHeight))
    cursorY += titleHeight + 12

    // Metadata strip.
    drawMetadataStrip()
    cursorY += 16
  }

  private mutating func drawMetadataStrip() {
    var items: [(label: String, value: String)] = []
    if !document.scopeSummary.isEmpty {
      items.append(("SCOPE", document.scopeSummary))
    }
    items.append(("AUTHOR", document.modelName))
    items.append(("GENERATED", document.writtenAt.formatted(.dateTime.month(.abbreviated).day().year().hour().minute())))

    let padX: CGFloat = 12
    let padY: CGFloat = 9
    let colGap: CGFloat = 14
    let weights: [CGFloat] = items.count == 3 ? [0.50, 0.25, 0.25] : Array(repeating: 1.0 / CGFloat(max(1, items.count)), count: items.count)
    let innerWidth = contentWidth - padX * 2 - colGap * CGFloat(max(0, items.count - 1))

    var colWidths: [CGFloat] = []
    var maxColHeight: CGFloat = 0
    for (idx, item) in items.enumerated() {
      let w = innerWidth * weights[idx]
      colWidths.append(w)
      let labelH: CGFloat = 11
      let valAttr = attributed(item.value, font: PaperTheme.sans(8.5, weight: .medium), color: PaperTheme.ink, lineSpacing: 2)
      let valH = measureText(valAttr, width: w)
      maxColHeight = max(maxColHeight, labelH + 2 + valH)
    }

    let boxHeight = maxColHeight + padY * 2
    let boxRect = CGRect(x: marginX, y: cursorY, width: contentWidth, height: boxHeight)
    fillRoundedRect(boxRect, radius: 5, color: PaperTheme.mintWash)
    strokeRoundedRect(boxRect, radius: 5, color: PaperTheme.border, width: 0.7)

    var x = marginX + padX
    for (idx, item) in items.enumerated() {
      let w = colWidths[idx]
      if idx > 0 {
        let sepX = x - colGap / 2
        drawLine(from: CGPoint(x: sepX, y: cursorY + 8), to: CGPoint(x: sepX, y: cursorY + boxHeight - 8),
                 color: PaperTheme.border, width: 0.6)
      }
      let labelAttr = attributed(item.label, font: PaperTheme.sans(6.8, weight: .bold), color: PaperTheme.pine, kern: 0.9)
      drawSingleLine(labelAttr, x: x, topY: cursorY + padY)

      let valAttr = attributed(item.value, font: PaperTheme.sans(8.5, weight: .medium), color: PaperTheme.ink, lineSpacing: 2)
      let valH = measureText(valAttr, width: w)
      drawWrappedText(valAttr, in: CGRect(x: x, y: cursorY + padY + 12, width: w, height: valH))
      x += w + colGap
    }
    cursorY += boxHeight
  }

  private mutating func drawExecutiveSummary() {
    guard !document.headline.isEmpty || !document.summary.isEmpty else { return }

    let padLeft: CGFloat = 18
    let padRight: CGFloat = 16
    let padY: CGFloat = 14
    let innerW = contentWidth - padLeft - padRight

    let eyebrowH: CGFloat = 12
    let headlineAttr = attributed(document.headline, font: PaperTheme.serif(13.5, bold: true), color: PaperTheme.forest, lineSpacing: 4)
    let headlineH = document.headline.isEmpty ? 0 : measureText(headlineAttr, width: innerW)
    let summaryAttr = attributed(document.summary, font: PaperTheme.sans(9.75, weight: .regular), color: PaperTheme.inkSecondary, lineSpacing: 4.5)
    let summaryH = document.summary.isEmpty ? 0 : measureText(summaryAttr, width: innerW)

    var contentH = eyebrowH + 6
    if headlineH > 0 { contentH += headlineH }
    if headlineH > 0 && summaryH > 0 { contentH += 7 }
    if summaryH > 0 { contentH += summaryH }

    let boxH = contentH + padY * 2
    ensureSpace(boxH + 14)

    let boxRect = CGRect(x: marginX, y: cursorY, width: contentWidth, height: boxH)
    fillRoundedRect(boxRect, radius: 5, color: PaperTheme.sageTint)
    strokeRoundedRect(boxRect, radius: 5, color: PaperTheme.borderStrong, width: 0.75)

    // Left forest-green editorial accent strip.
    context.saveGState()
    addRoundedRectPath(boxRect, radius: 5)
    context.clip()
    fillRect(CGRect(x: boxRect.minX, y: boxRect.minY, width: 4, height: boxRect.height), color: PaperTheme.forest)
    context.restoreGState()

    var y = cursorY + padY
    let eyebrow = attributed("EXECUTIVE SUMMARY", font: PaperTheme.sans(7.5, weight: .bold), color: PaperTheme.pine, kern: 1.2)
    drawSingleLine(eyebrow, x: marginX + padLeft, topY: y)
    y += eyebrowH + 6

    if headlineH > 0 {
      drawWrappedText(headlineAttr, in: CGRect(x: marginX + padLeft, y: y, width: innerW, height: headlineH))
      y += headlineH + (summaryH > 0 ? 7 : 0)
    }
    if summaryH > 0 {
      drawWrappedText(summaryAttr, in: CGRect(x: marginX + padLeft, y: y, width: innerW, height: summaryH))
    }

    cursorY += boxH + 18
  }

  // MARK: Section Header

  private mutating func drawSectionHeader(_ title: String) {
    // Keep header attached to following content (card or chart).
    ensureSpace(128)
    sectionIndex += 1
    let numberText = String(format: "%02d", sectionIndex)

    // Number pill.
    let badgeRect = CGRect(x: marginX, y: cursorY, width: 22, height: 15)
    fillRoundedRect(badgeRect, radius: 3, color: PaperTheme.forest)
    let numAttr = attributed(numberText, font: PaperTheme.sans(8, weight: .bold), color: PaperTheme.paper)
    let numWidth = singleLineWidth(numAttr)
    drawSingleLine(numAttr, x: badgeRect.minX + (badgeRect.width - numWidth) / 2, topY: cursorY + 2.5)

    // Uppercase editorial section title.
    let titleAttr = attributed(title.uppercased(), font: PaperTheme.sans(9.5, weight: .bold), color: PaperTheme.forest, kern: 1.1)
    let titleX = marginX + 29
    drawSingleLine(titleAttr, x: titleX, topY: cursorY + 1.5)

    let ruleStartX = min(pageWidth - marginX - 16, titleX + singleLineWidth(titleAttr) + 10)
    drawLine(from: CGPoint(x: ruleStartX, y: cursorY + 7.5),
             to: CGPoint(x: pageWidth - marginX, y: cursorY + 7.5),
             color: PaperTheme.borderStrong, width: 0.75)

    cursorY += 24
  }

  // MARK: Findings & Suggestions

  private mutating func drawFindingCard(_ finding: PostProblem, isStrength: Bool) {
    let accent = isStrength ? PaperTheme.pine : PaperTheme.caution
    let iconBg = isStrength ? PaperTheme.badgeFill : PaperTheme.cautionFill
    let cardBorder = isStrength ? PaperTheme.border : PaperTheme.cautionBorder

    let padLeft: CGFloat = 16
    let padRight: CGFloat = 14
    let padY: CGFloat = 11
    let iconSize: CGFloat = 16
    let textX = marginX + padLeft + iconSize + 10
    let textW = marginX + contentWidth - padRight - textX

    let titleAttr = attributed(finding.title, font: PaperTheme.sans(10, weight: .bold), color: PaperTheme.forest, lineSpacing: 2.5)
    let titleH = measureText(titleAttr, width: textW)
    let detailAttr = attributed(finding.detail, font: PaperTheme.sans(9.2, weight: .regular), color: PaperTheme.inkSecondary, lineSpacing: 3.5)
    let detailH = finding.detail.isEmpty ? 0 : measureText(detailAttr, width: textW)

    var evidenceH: CGFloat = 0
    var evidenceAttr: NSAttributedString?
    if let ev = finding.evidence, !ev.trimmed.isEmpty {
      let attr = attributed("Measured evidence · \(ev.trimmed)", font: PaperTheme.sans(8, weight: .medium), color: accent, lineSpacing: 2)
      evidenceAttr = attr
      evidenceH = measureText(attr, width: textW - 14) + 10
    }

    var bodyH = titleH
    if detailH > 0 { bodyH += 4 + detailH }
    if evidenceH > 0 { bodyH += 7 + evidenceH }
    let cardH = max(bodyH, iconSize) + padY * 2

    ensureSpace(cardH + 10)
    let cardRect = CGRect(x: marginX, y: cursorY, width: contentWidth, height: cardH)
    fillRoundedRect(cardRect, radius: 5, color: PaperTheme.surface)
    strokeRoundedRect(cardRect, radius: 5, color: cardBorder, width: 0.7)

    // Left accent strip.
    context.saveGState()
    addRoundedRectPath(cardRect, radius: 5)
    context.clip()
    fillRect(CGRect(x: cardRect.minX, y: cardRect.minY, width: 3.5, height: cardRect.height), color: accent)
    context.restoreGState()

    // Crisp vector icon badge.
    let iconCenter = CGPoint(x: marginX + padLeft + iconSize / 2, y: cursorY + padY + iconSize / 2)
    drawCircle(center: iconCenter, radius: iconSize / 2, fill: iconBg)
    if isStrength {
      drawCheckmark(center: iconCenter, size: 7, color: accent)
    } else {
      drawExclamation(center: iconCenter, size: 8, color: accent)
    }

    var y = cursorY + padY
    drawWrappedText(titleAttr, in: CGRect(x: textX, y: y, width: textW, height: titleH))
    y += titleH

    if detailH > 0 {
      y += 4
      drawWrappedText(detailAttr, in: CGRect(x: textX, y: y, width: textW, height: detailH))
      y += detailH
    }

    if let evidenceAttr, evidenceH > 0 {
      y += 7
      let evRect = CGRect(x: textX, y: y, width: textW, height: evidenceH)
      fillRoundedRect(evRect, radius: 3.5, color: isStrength ? PaperTheme.mintWash : PaperTheme.cautionFill)
      drawWrappedText(evidenceAttr, in: CGRect(x: textX + 7, y: y + 4.5, width: textW - 14, height: evidenceH - 8))
    }

    cursorY += cardH + 9
  }

  private mutating func drawSuggestionCard(_ suggestion: PostSuggestion) {
    let (badgeText, badgeColor, badgeFill): (String, CGColor, CGColor) = switch suggestion.target {
    case .draft: ("FOR THE DRAFT", PaperTheme.forest, PaperTheme.badgeFill)
    case .flow: ("FOR THE FLOW", PaperTheme.info, PaperTheme.infoFill)
    case .next: ("FOR YOUR NEXT POST", PaperTheme.olive, PaperTheme.oliveFill)
    }

    let padLeft: CGFloat = 16
    let padRight: CGFloat = 14
    let padY: CGFloat = 11
    let innerW = contentWidth - padLeft - padRight

    let badgeH: CGFloat = 15
    let titleAttr = attributed(suggestion.title, font: PaperTheme.sans(10, weight: .bold), color: PaperTheme.forest, lineSpacing: 2.5)
    let titleH = measureText(titleAttr, width: innerW)
    let detailAttr = attributed(suggestion.detail, font: PaperTheme.sans(9.2, weight: .regular), color: PaperTheme.inkSecondary, lineSpacing: 3.5)
    let detailH = suggestion.detail.isEmpty ? 0 : measureText(detailAttr, width: innerW)

    var contentH = badgeH + 6 + titleH
    if detailH > 0 { contentH += 4 + detailH }
    let cardH = contentH + padY * 2

    ensureSpace(cardH + 10)
    let cardRect = CGRect(x: marginX, y: cursorY, width: contentWidth, height: cardH)
    fillRoundedRect(cardRect, radius: 5, color: PaperTheme.surface)
    strokeRoundedRect(cardRect, radius: 5, color: PaperTheme.border, width: 0.7)

    context.saveGState()
    addRoundedRectPath(cardRect, radius: 5)
    context.clip()
    fillRect(CGRect(x: cardRect.minX, y: cardRect.minY, width: 3.5, height: cardRect.height), color: PaperTheme.leaf)
    context.restoreGState()

    var y = cursorY + padY
    drawPillBadge(badgeText, leftAlignedTo: marginX + padLeft, topY: y,
                  fill: badgeFill, stroke: PaperTheme.withAlpha(badgeColor, 0.3), textColor: badgeColor)
    y += badgeH + 6

    drawWrappedText(titleAttr, in: CGRect(x: marginX + padLeft, y: y, width: innerW, height: titleH))
    y += titleH

    if detailH > 0 {
      y += 4
      drawWrappedText(detailAttr, in: CGRect(x: marginX + padLeft, y: y, width: innerW, height: detailH))
    }

    cursorY += cardH + 9
  }

  // MARK: Comparisons & Flow Revision (Insights Reports)

  private mutating func drawComparisonsTable(_ groups: [InsightGroupComparison]) {
    let metricHeader = groups.first?.metricLabel ?? "Value"
    let headerH: CGFloat = 24
    let rowH: CGFloat = 24
    let totalH = headerH + CGFloat(groups.count) * rowH
    ensureSpace(min(totalH + 12, 120))

    let tableX = marginX
    let col1W = contentWidth * 0.56
    let col2W = contentWidth * 0.18
    let col3W = contentWidth * 0.26

    let tableRect = CGRect(x: tableX, y: cursorY, width: contentWidth, height: totalH)
    fillRoundedRect(tableRect, radius: 5, color: PaperTheme.surface)

    // Header band.
    context.saveGState()
    addRoundedRectPath(tableRect, radius: 5)
    context.clip()
    fillRect(CGRect(x: tableX, y: cursorY, width: contentWidth, height: headerH), color: PaperTheme.forest)

    drawSingleLine(attributed("GROUP", font: PaperTheme.sans(7.8, weight: .bold), color: PaperTheme.paper, kern: 0.8),
                   x: tableX + 12, topY: cursorY + 7)
    drawSingleLineRight(attributed("POSTS", font: PaperTheme.sans(7.8, weight: .bold), color: PaperTheme.paper, kern: 0.8),
                        rightX: tableX + col1W + col2W - 10, topY: cursorY + 7)
    drawSingleLineRight(attributed(metricHeader.uppercased(), font: PaperTheme.sans(7.8, weight: .bold), color: PaperTheme.paper, kern: 0.8),
                        rightX: tableX + contentWidth - 12, topY: cursorY + 7)

    var y = cursorY + headerH
    for (idx, group) in groups.enumerated() {
      if idx % 2 == 1 {
        fillRect(CGRect(x: tableX, y: y, width: contentWidth, height: rowH), color: PaperTheme.mintWash)
      }
      if idx > 0 {
        drawLine(from: CGPoint(x: tableX, y: y), to: CGPoint(x: tableX + contentWidth, y: y),
                 color: PaperTheme.border, width: 0.5)
      }
      drawSingleLine(attributed(group.groupName, font: PaperTheme.sans(9, weight: .medium), color: PaperTheme.ink),
                     x: tableX + 12, topY: y + 6.5)
      drawSingleLineRight(attributed("\(group.postCount)", font: PaperTheme.sans(9, weight: .regular), color: PaperTheme.inkSecondary),
                          rightX: tableX + col1W + col2W - 10, topY: y + 6.5)
      let valText = group.postCount > 0 ? group.formattedValue : "—"
      drawSingleLineRight(attributed(valText, font: PaperTheme.sans(9.5, weight: .bold), color: PaperTheme.forest),
                          rightX: tableX + col1W + col2W + col3W - 12, topY: y + 6)
      y += rowH
    }
    context.restoreGState()
    strokeRoundedRect(tableRect, radius: 5, color: PaperTheme.border, width: 0.75)

    cursorY += totalH + 14
  }

  private mutating func drawRevisionCard(_ revision: ReportPDFDocument.Revision) {
    let pad: CGFloat = 14
    let innerW = contentWidth - pad * 2
    var blocks: [(label: String, text: String, highlight: Bool)] = []
    if let step = revision.stepTitle, !step.isEmpty {
      blocks.append(("STEP", "\(revision.workflowName) · \(step)", false))
    } else {
      blocks.append(("FLOW", revision.workflowName, false))
    }
    if let current = revision.currentInstruction, !current.isEmpty {
      blocks.append(("CURRENT INSTRUCTION", current, false))
    }
    blocks.append(("SUGGESTED INSTRUCTION", revision.suggestedInstruction, true))
    if let version = revision.appliedVersionNumber {
      blocks.append(("STATUS", "Saved as version \(version)", false))
    }

    var totalContentH: CGFloat = 0
    var measured: [(String, NSAttributedString, CGFloat, Bool)] = []
    for block in blocks {
      let attr = attributed(block.text,
                            font: PaperTheme.sans(9.2, weight: block.highlight ? .medium : .regular),
                            color: block.highlight ? PaperTheme.forest : PaperTheme.inkSecondary,
                            lineSpacing: 3.5)
      let h = measureText(attr, width: innerW)
      measured.append((block.label, attr, h, block.highlight))
      totalContentH += 13 + h + 9
    }
    let cardH = totalContentH + pad * 2 - 9
    ensureSpace(cardH + 12)

    let rect = CGRect(x: marginX, y: cursorY, width: contentWidth, height: cardH)
    fillRoundedRect(rect, radius: 5, color: PaperTheme.surface)
    strokeRoundedRect(rect, radius: 5, color: PaperTheme.borderStrong, width: 0.75)

    var y = cursorY + pad
    for (label, attr, h, _) in measured {
      drawSingleLine(attributed(label, font: PaperTheme.sans(7.2, weight: .bold), color: PaperTheme.pine, kern: 0.9),
                     x: marginX + pad, topY: y)
      y += 12
      drawWrappedText(attr, in: CGRect(x: marginX + pad, y: y, width: innerW, height: h))
      y += h + 10
    }
    cursorY += cardH + 14
  }

  private mutating func drawMethodologyNote() {
    var lines: [String] = []
    if !document.caveatText.isEmpty {
      lines.append(document.caveatText)
    }
    if !document.exclusionReasons.isEmpty {
      let summary = document.exclusionReasons.map { "\($0.count) \($0.reason)" }.joined(separator: " · ")
      lines.append("Excluded observations: \(summary).")
    }
    let formattedDate = document.writtenAt.formatted(.dateTime.month(.wide).day().year().hour().minute())
    lines.append("Prepared by \(document.modelName) on \(formattedDate).")

    let body = lines.joined(separator: " ")
    let pad: CGFloat = 12
    let innerW = contentWidth - pad * 2
    let bodyAttr = attributed(body, font: PaperTheme.sans(8.3, weight: .regular), color: PaperTheme.inkMuted, lineSpacing: 3.2)
    let bodyH = measureText(bodyAttr, width: innerW)
    let boxH = 14 + 4 + bodyH + pad * 2

    ensureSpace(boxH + 8)
    cursorY += 4
    let rect = CGRect(x: marginX, y: cursorY, width: contentWidth, height: boxH)
    fillRoundedRect(rect, radius: 5, color: PaperTheme.mintWash)
    strokeRoundedRect(rect, radius: 5, color: PaperTheme.border, width: 0.65)

    drawSingleLine(attributed("NOTES & METHODOLOGY", font: PaperTheme.sans(7.2, weight: .bold), color: PaperTheme.pine, kern: 1.0),
                   x: marginX + pad, topY: cursorY + pad)
    drawWrappedText(bodyAttr, in: CGRect(x: marginX + pad, y: cursorY + pad + 14, width: innerW, height: bodyH))
    cursorY += boxH + 10
  }

  // MARK: AgentUISpec Vector Rendering

  private mutating func drawSpecElement(id: String, in spec: AgentUISpec, x: CGFloat, width: CGFloat) {
    guard let element = spec.elements[id] else { return }
    switch element.type {
    case .stack:
      drawSpecStack(element, in: spec, x: x, width: width)
    case .grid:
      drawSpecGrid(element, in: spec, x: x, width: width)
    case .card:
      drawSpecCard(element, in: spec, x: x, width: width)
    case .disclosure:
      drawSpecDisclosure(element, in: spec, x: x, width: width)
    case .tabs:
      drawSpecTabs(element, in: spec, x: x, width: width)
    case .stat:
      let h = measureStatHeight(element, width: width)
      ensureSpace(h + 10)
      drawStatCard(element, in: CGRect(x: x, y: cursorY, width: width, height: h))
      cursorY += h + 10
    case .lineChart:
      drawLineChart(element, x: x, width: width)
    case .barChart:
      drawBarChart(element, x: x, width: width)
    case .columnChart:
      drawColumnChart(element, x: x, width: width)
    case .keyValue:
      drawKeyValue(element, x: x, width: width)
    case .table:
      drawSpecTable(element, x: x, width: width)
    case .callout:
      drawSpecCallout(element, x: x, width: width)
    case .heading:
      drawSpecHeading(element, x: x, width: width)
    case .text:
      drawSpecText(element, x: x, width: width)
    case .badge:
      drawSpecBadge(element, x: x)
    case .list:
      drawSpecList(element, x: x, width: width)
    case .steps:
      drawSpecSteps(element, x: x, width: width)
    case .progress:
      drawSpecProgress(element, x: x, width: width)
    case .code:
      drawSpecCode(element, x: x, width: width)
    case .divider:
      ensureSpace(14)
      drawLine(from: CGPoint(x: x, y: cursorY + 5), to: CGPoint(x: x + width, y: cursorY + 5),
               color: PaperTheme.border, width: 0.6)
      cursorY += 12
    default:
      break
    }
  }

  private mutating func drawSpecStack(_ element: AgentUIElement, in spec: AgentUISpec, x: CGFloat, width: CGFloat) {
    let gap: CGFloat = switch element.props["gap"]?.stringValue?.lowercased() {
    case "none": 0
    case "small": 6
    case "large": 12
    default: 8
    }
    let horizontal = element.props["direction"]?.stringValue?.lowercased() == "horizontal"
    let children = element.children.filter { spec.elements[$0] != nil }
    guard !children.isEmpty else { return }

    if horizontal && children.allSatisfy({ spec.elements[$0]?.type == .stat }) {
      drawStatRow(children.compactMap { spec.elements[$0] }, x: x, width: width, gap: max(gap, 10))
      return
    }

    if horizontal && children.count > 1 {
      let colGap = max(gap, 10)
      let colW = (width - colGap * CGFloat(children.count - 1)) / CGFloat(children.count)
      var visited = Set<String>()
      let colHeights = children.map { measureSpecElement(id: $0, in: spec, width: colW, visited: &visited) }
      let rowH = colHeights.max() ?? 0
      if rowH > 0 && rowH <= maxSinglePageHeight {
        ensureSpace(rowH + 4)
        let startY = cursorY
        let allCards = children.allSatisfy { spec.elements[$0]?.type == .card }
        let matchedCardH = allCards ? max(48, rowH - 12) : nil
        var maxY = startY
        for (idx, childID) in children.enumerated() {
          cursorY = startY
          if let matchedCardH, let cardEl = spec.elements[childID] {
            drawSpecCard(cardEl, in: spec, x: x + CGFloat(idx) * (colW + colGap), width: colW, minCardHeight: matchedCardH)
          } else {
            drawSpecElement(id: childID, in: spec, x: x + CGFloat(idx) * (colW + colGap), width: colW)
          }
          maxY = max(maxY, cursorY)
        }
        cursorY = maxY
      } else {
        for childID in children {
          drawSpecElement(id: childID, in: spec, x: x, width: width)
        }
      }
    } else {
      for (idx, childID) in children.enumerated() {
        if spec.elements[childID]?.type == .heading, idx + 1 < children.count {
          var visited = Set<String>()
          let headingH = measureSpecElement(id: childID, in: spec, width: width, visited: &visited)
          let nextH = measureSpecElement(id: children[idx + 1], in: spec, width: width, visited: &visited)
          ensureSpace(min(headingH + min(nextH, 120), maxSinglePageHeight))
        }
        drawSpecElement(id: childID, in: spec, x: x, width: width)
      }
    }
  }

  private mutating func drawSpecGrid(_ element: AgentUIElement, in spec: AgentUISpec, x: CGFloat, width: CGFloat) {
    let requestedCols = min(4, max(1, element.props["columns"]?.intValue ?? 2))
    let children = element.children.filter { spec.elements[$0] != nil }
    guard !children.isEmpty else { return }
    let cols = min(requestedCols, children.count)
    let gap: CGFloat = 10

    // Group into rows so stats, charts, and cards align cleanly and never break mid-row across pages.
    var index = 0
    while index < children.count {
      let slice = Array(children[index..<min(index + cols, children.count)])
      let elements = slice.compactMap { spec.elements[$0] }
      if elements.allSatisfy({ $0.type == .stat }) {
        drawStatRow(elements, x: x, width: width, gap: gap, totalColumns: cols)
      } else if cols == 1 || slice.count == 1 {
        for childID in slice {
          drawSpecElement(id: childID, in: spec, x: x, width: width)
        }
      } else {
        let colW = (width - gap * CGFloat(cols - 1)) / CGFloat(cols)
        var visited = Set<String>()
        let heights = slice.map { measureSpecElement(id: $0, in: spec, width: colW, visited: &visited) }
        let rowH = heights.max() ?? 0
        if rowH > 0 && rowH <= maxSinglePageHeight {
          ensureSpace(rowH + 4)
          let rowStartY = cursorY
          let allCards = elements.allSatisfy { $0.type == .card }
          let matchedCardH = allCards ? max(48, rowH - 12) : nil
          var maxRowY = rowStartY
          for (colIdx, childID) in slice.enumerated() {
            cursorY = rowStartY
            if let matchedCardH, let cardEl = spec.elements[childID] {
              drawSpecCard(cardEl, in: spec, x: x + CGFloat(colIdx) * (colW + gap), width: colW, minCardHeight: matchedCardH)
            } else {
              drawSpecElement(id: childID, in: spec, x: x + CGFloat(colIdx) * (colW + gap), width: colW)
            }
            maxRowY = max(maxRowY, cursorY)
          }
          cursorY = maxRowY
        } else {
          // Row exceeds a single page: stack full-width so content flows cleanly across page breaks.
          for childID in slice {
            drawSpecElement(id: childID, in: spec, x: x, width: width)
          }
        }
      }
      index += cols
    }
  }

  /// Estimates the vertical height of any `AgentUISpec` subtree so multi-column rows and cards
  /// can stay together on one page without splitting columns across page breaks.
  private func measureSpecElement(id: String, in spec: AgentUISpec, width: CGFloat, visited: inout Set<String>) -> CGFloat {
    guard visited.insert(id).inserted, let element = spec.elements[id] else { return 0 }
    defer { visited.remove(id) }
    switch element.type {
    case .stack:
      let gap: CGFloat = switch element.props["gap"]?.stringValue?.lowercased() {
      case "none": 0
      case "small": 6
      case "large": 12
      default: 8
      }
      let children = element.children.filter { spec.elements[$0] != nil }
      guard !children.isEmpty else { return 0 }
      let horizontal = element.props["direction"]?.stringValue?.lowercased() == "horizontal"
      if horizontal && children.allSatisfy({ spec.elements[$0]?.type == .stat }) {
        let colGap = max(gap, 10)
        let colW = (width - colGap * CGFloat(children.count - 1)) / CGFloat(children.count)
        let rowH = children.compactMap { spec.elements[$0] }.map { measureStatHeight($0, width: colW) }.max() ?? 64
        return rowH + 12
      }
      if horizontal && children.count > 1 {
        let colGap = max(gap, 10)
        let colW = (width - colGap * CGFloat(children.count - 1)) / CGFloat(children.count)
        return children.map { measureSpecElement(id: $0, in: spec, width: colW, visited: &visited) }.max() ?? 0
      }
      return children.reduce(0) { $0 + measureSpecElement(id: $1, in: spec, width: width, visited: &visited) }

    case .grid:
      let requestedCols = min(4, max(1, element.props["columns"]?.intValue ?? 2))
      let children = element.children.filter { spec.elements[$0] != nil }
      guard !children.isEmpty else { return 0 }
      let cols = min(requestedCols, children.count)
      let gap: CGFloat = 10
      let colW = (width - gap * CGFloat(cols - 1)) / CGFloat(cols)
      var total: CGFloat = 0
      var idx = 0
      while idx < children.count {
        let slice = Array(children[idx..<min(idx + cols, children.count)])
        let elements = slice.compactMap { spec.elements[$0] }
        if elements.allSatisfy({ $0.type == .stat }) {
          let rowH = elements.map { measureStatHeight($0, width: colW) }.max() ?? 64
          total += rowH + 12
        } else {
          total += slice.map { measureSpecElement(id: $0, in: spec, width: colW, visited: &visited) }.max() ?? 0
        }
        idx += cols
      }
      return total

    case .card:
      return measureCardHeight(element, in: spec, width: width, visited: &visited) + 12

    case .disclosure:
      var h: CGFloat = 0
      if let title = element.props["title"]?.stringValue, !title.isEmpty {
        let attr = attributed(title, font: PaperTheme.sans(9.4, weight: .bold), color: PaperTheme.forest)
        h += measureText(attr, width: width) + 6
      }
      for childID in element.children {
        h += measureSpecElement(id: childID, in: spec, width: width, visited: &visited)
      }
      return h

    case .tabs:
      let titles = element.props["tabs"]?.arrayValue?.compactMap(\.stringValue) ?? []
      var h: CGFloat = 0
      for (idx, childID) in element.children.enumerated() {
        if titles.indices.contains(idx), !titles[idx].isEmpty { h += 20 }
        h += measureSpecElement(id: childID, in: spec, width: width, visited: &visited)
      }
      return h

    case .stat:
      return measureStatHeight(element, width: width) + 10

    case .lineChart:
      let title = element.props["title"]?.stringValue ?? ""
      let headerH: CGFloat = title.isEmpty ? 8 : 26
      return headerH + 144 + 34 + 12

    case .barChart:
      let title = element.props["title"]?.stringValue ?? ""
      let items = element.props["items"]?.arrayValue ?? []
      guard !items.isEmpty else { return 0 }
      let titleH: CGFloat = title.isEmpty ? 0 : 22
      return 24 + titleH + CGFloat(items.count) * 28 - 4 + 12

    case .columnChart:
      let title = element.props["title"]?.stringValue ?? ""
      let headerH: CGFloat = title.isEmpty ? 8 : 26
      return headerH + 138 + 34 + 12

    case .keyValue:
      let items = element.props["items"]?.arrayValue ?? []
      return items.isEmpty ? 0 : CGFloat(items.count) * 23 + 10

    case .table:
      let columns = element.props["columns"]?.arrayValue ?? []
      let rows = element.props["rows"]?.arrayValue ?? []
      guard !columns.isEmpty else { return 0 }
      let captionH: CGFloat = (element.props["caption"]?.stringValue?.isEmpty == false) ? 15 : 0
      return captionH + 22 + CGFloat(rows.count) * 22 + 12

    case .callout:
      let title = element.props["title"]?.stringValue ?? ""
      let text = element.props["text"]?.stringValue ?? ""
      let innerW = max(40, width - 27)
      let th = title.isEmpty ? 0 : measureText(attributed(title, font: PaperTheme.sans(9.3, weight: .bold), color: PaperTheme.forest), width: innerW)
      let bh = text.isEmpty ? 0 : measureText(attributed(text, font: PaperTheme.sans(8.8, weight: .regular), color: PaperTheme.inkSecondary, lineSpacing: 3), width: innerW)
      var contentH = th + bh
      if th > 0 && bh > 0 { contentH += 3 }
      return max(24, contentH) + 20 + 10

    case .heading:
      let text = element.props["text"]?.stringValue ?? ""
      guard !text.isEmpty else { return 0 }
      let level = element.props["level"]?.intValue ?? 2
      let font = level == 1 ? PaperTheme.serif(13.5, bold: true) : PaperTheme.sans(level == 3 ? 9.5 : 10.5, weight: .bold)
      return measureText(attributed(text, font: font, color: PaperTheme.forest, lineSpacing: 2.5), width: width) + 6

    case .text:
      let raw = (element.props["text"]?.stringValue ?? "").replacingOccurrences(of: "**", with: "")
      guard !raw.isEmpty else { return 0 }
      let size: CGFloat = switch element.props["size"]?.stringValue?.lowercased() {
      case "small": 8.3
      case "large": 11.5
      default: 9.2
      }
      let weight: PaperTheme.SansWeight = switch element.props["weight"]?.stringValue?.lowercased() {
      case "bold": .bold
      case "semibold": .medium
      default: .regular
      }
      return measureText(attributed(raw, font: PaperTheme.sans(size, weight: weight), color: PaperTheme.inkSecondary, lineSpacing: 3.2), width: width) + 6

    case .badge:
      return (element.props["text"]?.stringValue?.isEmpty == false) ? 20 : 0

    case .list:
      let items = element.props["items"]?.arrayValue?.compactMap(\.stringValue) ?? []
      guard !items.isEmpty else { return 0 }
      let itemsH = items.reduce(CGFloat(0)) { sum, item in
        let attr = attributed(item, font: PaperTheme.sans(9.1, weight: .regular), color: PaperTheme.inkSecondary, lineSpacing: 3)
        return sum + measureText(attr, width: max(30, width - 16)) + 5
      }
      return itemsH + 4

    case .steps:
      let items = element.props["items"]?.arrayValue ?? []
      return items.enumerated().reduce(CGFloat(0)) { sum, pair in
        let title = "\(pair.offset + 1). \(pair.element["title"]?.stringValue ?? "")"
        let detail = pair.element["detail"]?.stringValue ?? ""
        let th = measureText(attributed(title, font: PaperTheme.sans(9.2, weight: .bold), color: PaperTheme.forest), width: max(30, width - 10))
        let dh = detail.isEmpty ? 0 : measureText(attributed(detail, font: PaperTheme.sans(8.5, weight: .regular), color: PaperTheme.inkSecondary, lineSpacing: 2.5), width: max(30, width - 10))
        return sum + th + (dh > 0 ? 2 + dh + 6 : 4)
      }

    case .progress:
      return 28

    case .code:
      let code = element.props["code"]?.stringValue ?? ""
      guard !code.isEmpty else { return 0 }
      return measureText(attributed(code, font: PaperTheme.mono(8), color: PaperTheme.ink, lineSpacing: 2.5), width: max(30, width - 18)) + 24

    case .divider:
      return 12

    default:
      return 0
    }
  }

  private func measureCardHeight(_ element: AgentUIElement, in spec: AgentUISpec, width: CGFloat, visited: inout Set<String>) -> CGFloat {
    let padX: CGFloat = 14
    let padY: CGFloat = 12
    let innerW = max(40, width - padX * 2)
    let title = element.props["title"]?.stringValue ?? ""
    let subtitle = element.props["subtitle"]?.stringValue ?? ""
    var h: CGFloat = padY
    if !title.isEmpty {
      h += measureText(attributed(title, font: PaperTheme.sans(9.5, weight: .bold), color: PaperTheme.forest), width: innerW)
      if !subtitle.isEmpty {
        h += 2 + measureText(attributed(subtitle, font: PaperTheme.sans(8.3, weight: .regular), color: PaperTheme.inkMuted), width: innerW)
      }
      h += 10
    }
    for childID in element.children {
      h += measureSpecElement(id: childID, in: spec, width: innerW, visited: &visited)
    }
    h += max(4, padY - 4)
    return max(44, h)
  }

  private mutating func drawStatRow(_ stats: [AgentUIElement], x: CGFloat, width: CGFloat, gap: CGFloat, totalColumns: Int? = nil) {
    guard !stats.isEmpty else { return }
    let cols = totalColumns ?? stats.count
    let colW = (width - gap * CGFloat(cols - 1)) / CGFloat(cols)
    let rowH = stats.map { measureStatHeight($0, width: colW) }.max() ?? 64
    ensureSpace(rowH + 12)

    for (idx, stat) in stats.enumerated() {
      let rect = CGRect(x: x + CGFloat(idx) * (colW + gap), y: cursorY, width: colW, height: rowH)
      drawStatCard(stat, in: rect)
    }
    cursorY += rowH + 12
  }

  private func measureStatHeight(_ element: AgentUIElement, width: CGFloat) -> CGFloat {
    let padX: CGFloat = 11
    let innerW = max(40, width - padX * 2)
    var h: CGFloat = 12 // top accent + padding
    if let label = element.props["label"]?.stringValue, !label.isEmpty {
      let attr = attributed(label.uppercased(), font: PaperTheme.sans(7.2, weight: .bold), color: PaperTheme.inkMuted, kern: 0.7)
      h += measureText(attr, width: innerW) + 4
    }
    h += 24 // formatted number
    if let detail = element.props["detail"]?.stringValue, !detail.isEmpty {
      let attr = attributed(detail, font: PaperTheme.sans(7.8, weight: .regular), color: PaperTheme.inkMuted, lineSpacing: 2)
      h += 4 + measureText(attr, width: innerW)
    }
    if let trend = element.props["trend"]?.arrayValue, trend.count > 1 {
      h += 26
    }
    h += 10 // bottom padding
    return max(62, h)
  }

  private func drawStatCard(_ element: AgentUIElement, in rect: CGRect) {
    let tone = element.props["tone"]?.stringValue
    let accent = tone == nil ? PaperTheme.pine : PaperTheme.tone(tone)

    fillRoundedRect(rect, radius: 5, color: PaperTheme.surface)
    strokeRoundedRect(rect, radius: 5, color: PaperTheme.border, width: 0.75)

    // Top subtle green rule inside the card.
    context.saveGState()
    addRoundedRectPath(rect, radius: 5)
    context.clip()
    fillRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 2.5), color: accent)
    context.restoreGState()

    let padX: CGFloat = 11
    let innerW = max(40, rect.width - padX * 2)
    var y = rect.minY + 11

    if let label = element.props["label"]?.stringValue, !label.isEmpty {
      let attr = attributed(label.uppercased(), font: PaperTheme.sans(7.2, weight: .bold), color: PaperTheme.inkMuted, kern: 0.7)
      let lh = measureText(attr, width: innerW)
      drawWrappedText(attr, in: CGRect(x: rect.minX + padX, y: y, width: innerW, height: lh))
      y += lh + 4
    }

    let formatted = AgentUIFormatter.format(
      element.props["value"],
      format: element.props["format"]?.stringValue,
      currency: element.props["currency"]?.stringValue
    )
    // Scale number font slightly if value string is long.
    let numSize: CGFloat = formatted.count > 11 ? 14 : (formatted.count > 8 ? 16 : 18.5)
    let valAttr = attributed(formatted, font: PaperTheme.sans(numSize, weight: .bold), color: tone == nil ? PaperTheme.forest : accent)
    drawSingleLine(valAttr, x: rect.minX + padX, topY: y)
    y += 23

    if let detail = element.props["detail"]?.stringValue, !detail.isEmpty {
      let attr = attributed(detail, font: PaperTheme.sans(7.8, weight: .regular), color: PaperTheme.inkMuted, lineSpacing: 2)
      let dh = measureText(attr, width: innerW)
      drawWrappedText(attr, in: CGRect(x: rect.minX + padX, y: y, width: innerW, height: dh))
      y += dh + 4
    }

    if let trend = element.props["trend"]?.arrayValue, trend.count > 1 {
      let sparkRect = CGRect(x: rect.minX + padX, y: rect.maxY - 24, width: innerW, height: 15)
      drawSparkline(items: trend, in: sparkRect, color: accent)
    }
  }

  private func drawSparkline(items: [AgentUIValue], in rect: CGRect, color: CGColor) {
    let values = items.compactMap { $0["value"]?.numberValue ?? $0.numberValue }
    guard values.count > 1, let minV = values.min(), let maxV = values.max() else { return }
    let span = max(0.0001, maxV - minV)
    var pts: [CGPoint] = []
    for (i, v) in values.enumerated() {
      let px = rect.minX + rect.width * CGFloat(i) / CGFloat(values.count - 1)
      let norm = CGFloat((v - minV) / span)
      let py = rect.maxY - norm * rect.height
      pts.append(CGPoint(x: px, y: py))
    }
    drawPolyline(pts, color: color, width: 1.4)
    if let last = pts.last {
      drawCircle(center: last, radius: 2.3, fill: color)
    }
  }

  // MARK: Vector Charts (LineChart, BarChart, ColumnChart)

  private struct ChartPoint {
    let label: String
    let value: Double?
  }

  private func extractPoints(_ element: AgentUIElement) -> [ChartPoint] {
    (element.props["items"]?.arrayValue ?? []).prefix(120).map { item in
      ChartPoint(
        label: item["label"]?.displayText ?? "",
        value: item["value"]?.numberValue ?? item.numberValue
      )
    }
  }

  private mutating func drawLineChart(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let title = element.props["title"]?.stringValue ?? ""
    let format = element.props["format"]?.stringValue
    let currency = element.props["currency"]?.stringValue
    let valueLabel = element.props["valueLabel"]?.stringValue
    let points = extractPoints(element)
    let measured = points.compactMap(\.value)

    let headerH: CGFloat = title.isEmpty ? 8 : 26
    let plotH: CGFloat = 144
    let cardH = headerH + plotH + 34
    ensureSpace(cardH + 12)

    let cardRect = CGRect(x: x, y: cursorY, width: width, height: cardH)
    fillRoundedRect(cardRect, radius: 6, color: PaperTheme.surface)
    strokeRoundedRect(cardRect, radius: 6, color: PaperTheme.border, width: 0.75)

    if !title.isEmpty {
      let titleAttr = attributed(title, font: PaperTheme.sans(9.5, weight: .bold), color: PaperTheme.forest)
      drawSingleLine(titleAttr, x: x + 14, topY: cursorY + 11)
    }
    if let valueLabel, !valueLabel.isEmpty {
      drawPillBadge(valueLabel.uppercased(), rightAlignedTo: x + width - 14, topY: cursorY + 9,
                    fill: PaperTheme.mintWash, stroke: PaperTheme.border, textColor: PaperTheme.pine)
    }

    let plotLeft = x + 52
    let plotRight = x + width - 18
    let plotTop = cursorY + headerH + 8
    let plotBottom = plotTop + plotH
    let plotWidth = max(40, plotRight - plotLeft)

    guard !measured.isEmpty else {
      let empty = attributed("No data available", font: PaperTheme.sans(9, weight: .regular), color: PaperTheme.inkMuted)
      drawSingleLine(empty, x: plotLeft + 12, topY: plotTop + plotH / 2 - 6)
      cursorY += cardH + 12
      return
    }

    let maxRaw = measured.max() ?? 1
    let ticks = niceTicks(maxValue: maxRaw, desiredCount: 4)
    let yMax = max(ticks.last ?? 1, 0.0001)
    let xInset: CGFloat = 6
    let xSpan = max(20, plotWidth - xInset * 2)

    // Build contiguous segments so missing values break the line cleanly.
    var segments: [[(point: CGPoint, value: Double)]] = []
    var current: [(CGPoint, Double)] = []
    let count = max(1, points.count)
    for (idx, pt) in points.enumerated() {
      let px = count == 1 ? plotLeft + plotWidth / 2 : (plotLeft + xInset) + xSpan * CGFloat(idx) / CGFloat(count - 1)
      if let v = pt.value {
        let py = plotBottom - CGFloat(v / yMax) * plotH
        current.append((CGPoint(x: px, y: py), v))
      } else if !current.isEmpty {
        segments.append(current)
        current = []
      }
    }
    if !current.isEmpty { segments.append(current) }

    // Pre-blended botanical sage wash so PDF gradient renders airy and crisp in all viewers.
    let areaTop = PaperTheme.rgb(0.845, 0.925, 0.878)
    let areaBottom = PaperTheme.rgb(0.988, 0.995, 0.990)
    for seg in segments where seg.count > 1 {
      drawAreaFill(points: seg.map(\.point), baselineY: plotBottom, topColor: areaTop, bottomColor: areaBottom)
    }

    // Y-axis gridlines and tick labels over the light area wash for crisp readability.
    for tick in ticks {
      let frac = CGFloat(tick / yMax)
      let ty = plotBottom - frac * plotH
      drawLine(from: CGPoint(x: plotLeft, y: ty), to: CGPoint(x: plotRight, y: ty),
               color: tick == 0 ? PaperTheme.borderStrong : PaperTheme.border,
               width: tick == 0 ? 0.75 : 0.5,
               dashed: tick != 0)
      let labelText = compactAxisLabel(tick, format: format, currency: currency)
      let tickAttr = attributed(labelText, font: PaperTheme.sans(7.5, weight: .regular), color: PaperTheme.inkMuted)
      drawSingleLineRight(tickAttr, rightX: plotLeft - 7, topY: ty - 4.5)
    }

    // Crisp pine curve and point markers on top of gridlines.
    for seg in segments {
      if seg.count > 1 {
        drawPolyline(seg.map(\.point), color: PaperTheme.pine, width: 2.0)
      }
      // Show subtle dots if few points, and always highlight the final endpoint.
      if seg.count <= 14 {
        for item in seg.dropLast() {
          drawCircle(center: item.point, radius: 2.5, fill: PaperTheme.surface)
          strokeCircle(center: item.point, radius: 2.5, color: PaperTheme.pine, width: 1.4)
        }
      }
      if let last = seg.last {
        drawCircle(center: last.point, radius: 3.8, fill: PaperTheme.surface)
        drawCircle(center: last.point, radius: 2.8, fill: PaperTheme.forest)
      }
    }

    // Annotate final measured value cleanly above the last point.
    if let lastSeg = segments.last, let last = lastSeg.last {
      let valStr = AgentUIFormatter.format(.number(last.value), format: format, currency: currency)
      let valAttr = attributed(valStr, font: PaperTheme.sans(7.8, weight: .bold), color: PaperTheme.forest)
      let valW = singleLineWidth(valAttr)
      let labelX = min(plotRight - valW, max(plotLeft, last.point.x - valW / 2))
      let labelY = max(plotTop - 2, last.point.y - 17)
      drawSingleLine(valAttr, x: labelX, topY: labelY)
    }

    // X-axis labels cleanly spaced.
    let longest = points.map(\.label.count).max() ?? 1
    let room = max(2, Int(plotWidth / max(36, CGFloat(longest) * 5.2 + 12)))
    let step = max(1, Int((Double(points.count) / Double(room)).rounded(.up)))
    for idx in stride(from: 0, to: points.count, by: step) {
      let px = count == 1 ? plotLeft + plotWidth / 2 : (plotLeft + xInset) + xSpan * CGFloat(idx) / CGFloat(count - 1)
      let xAttr = attributed(points[idx].label, font: PaperTheme.sans(7.5, weight: .regular), color: PaperTheme.inkMuted)
      let tw = singleLineWidth(xAttr)
      let clampedX = min(plotRight - tw, max(plotLeft, px - tw / 2))
      drawSingleLine(xAttr, x: clampedX, topY: plotBottom + 7)
    }

    cursorY += cardH + 12
  }

  private mutating func drawBarChart(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let title = element.props["title"]?.stringValue ?? ""
    let format = element.props["format"]?.stringValue
    let currency = element.props["currency"]?.stringValue
    let items = element.props["items"]?.arrayValue ?? []
    guard !items.isEmpty else { return }

    let maxVal = max(0.0001, items.compactMap { $0["value"]?.numberValue }.max() ?? 1)
    let padX: CGFloat = 14
    let padY: CGFloat = 12
    let titleH: CGFloat = title.isEmpty ? 0 : 22
    let rowH: CGFloat = 28
    let cardH = padY * 2 + titleH + CGFloat(items.count) * rowH - 4
    ensureSpace(min(cardH + 12, maxSinglePageHeight))

    let cardRect = CGRect(x: x, y: cursorY, width: width, height: cardH)
    fillRoundedRect(cardRect, radius: 6, color: PaperTheme.surface)
    strokeRoundedRect(cardRect, radius: 6, color: PaperTheme.border, width: 0.75)

    var y = cursorY + padY
    if !title.isEmpty {
      let titleAttr = attributed(title, font: PaperTheme.sans(9.5, weight: .bold), color: PaperTheme.forest)
      drawSingleLine(titleAttr, x: x + padX, topY: y)
      y += titleH
    }

    let innerW = width - padX * 2
    let palette: [CGColor] = [PaperTheme.forest, PaperTheme.sageBar, PaperTheme.leaf, PaperTheme.pine]

    for (idx, item) in items.enumerated() {
      let label = item["label"]?.stringValue ?? ""
      let val = max(0, item["value"]?.numberValue ?? 0)
      let detail = item["detail"]?.stringValue
      let formatted = AgentUIFormatter.format(item["value"], format: format, currency: currency)
      let isHighlight = idx == 0 || label.localizedCaseInsensitiveContains("this post")
      let barColor: CGColor = if let tone = item["tone"]?.stringValue {
        PaperTheme.tone(tone)
      } else if isHighlight {
        PaperTheme.forest
      } else {
        palette[min(idx, palette.count - 1)]
      }

      let labelAttr = attributed(truncated(label, maxChars: 52),
                                 font: PaperTheme.sans(8.8, weight: isHighlight ? .bold : .medium),
                                 color: isHighlight ? PaperTheme.forest : PaperTheme.ink)
      drawSingleLine(labelAttr, x: x + padX, topY: y)

      let valAttr = attributed(formatted, font: PaperTheme.sans(9, weight: .bold), color: PaperTheme.forest)
      drawSingleLineRight(valAttr, rightX: x + width - padX, topY: y)

      if let detail, !detail.isEmpty {
        let valW = singleLineWidth(valAttr)
        let detAttr = attributed(detail, font: PaperTheme.sans(7.8, weight: .regular), color: PaperTheme.inkMuted)
        drawSingleLineRight(detAttr, rightX: x + width - padX - valW - 8, topY: y + 0.8)
      }

      let barY = y + 14
      let trackRect = CGRect(x: x + padX, y: barY, width: innerW, height: 7.5)
      fillRoundedRect(trackRect, radius: 3.75, color: PaperTheme.track)
      if val > 0 {
        let fillW = max(7.5, innerW * CGFloat(val / maxVal))
        fillRoundedRect(CGRect(x: x + padX, y: barY, width: fillW, height: 7.5), radius: 3.75, color: barColor)
      }
      y += rowH
    }

    cursorY += cardH + 12
  }

  private mutating func drawColumnChart(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let title = element.props["title"]?.stringValue ?? ""
    let format = element.props["format"]?.stringValue
    let currency = element.props["currency"]?.stringValue
    let points = extractPoints(element)
    let measured = points.compactMap(\.value)

    let headerH: CGFloat = title.isEmpty ? 8 : 26
    let plotH: CGFloat = 138
    let cardH = headerH + plotH + 34
    ensureSpace(cardH + 12)

    let cardRect = CGRect(x: x, y: cursorY, width: width, height: cardH)
    fillRoundedRect(cardRect, radius: 6, color: PaperTheme.surface)
    strokeRoundedRect(cardRect, radius: 6, color: PaperTheme.border, width: 0.75)

    if !title.isEmpty {
      drawSingleLine(attributed(title, font: PaperTheme.sans(9.5, weight: .bold), color: PaperTheme.forest),
                     x: x + 14, topY: cursorY + 11)
    }

    let plotLeft = x + 52
    let plotRight = x + width - 18
    let plotTop = cursorY + headerH + 8
    let plotBottom = plotTop + plotH
    let plotWidth = max(40, plotRight - plotLeft)

    guard !measured.isEmpty else {
      cursorY += cardH + 12
      return
    }

    let ticks = niceTicks(maxValue: measured.max() ?? 1, desiredCount: 4)
    let yMax = max(ticks.last ?? 1, 0.0001)

    for tick in ticks {
      let ty = plotBottom - CGFloat(tick / yMax) * plotH
      drawLine(from: CGPoint(x: plotLeft, y: ty), to: CGPoint(x: plotRight, y: ty),
               color: tick == 0 ? PaperTheme.borderStrong : PaperTheme.border,
               width: tick == 0 ? 0.75 : 0.5, dashed: tick != 0)
      let labelText = compactAxisLabel(tick, format: format, currency: currency)
      drawSingleLineRight(attributed(labelText, font: PaperTheme.sans(7.5, weight: .regular), color: PaperTheme.inkMuted),
                          rightX: plotLeft - 7, topY: ty - 4.5)
    }

    let count = max(1, points.count)
    let slotW = plotWidth / CGFloat(count)
    let barW = min(28, max(5, slotW * 0.58))
    let longest = points.map(\.label.count).max() ?? 1
    let room = max(2, Int(plotWidth / max(36, CGFloat(longest) * 5.2 + 10)))
    let step = max(1, Int((Double(count) / Double(room)).rounded(.up)))

    for (idx, pt) in points.enumerated() {
      let centerX = plotLeft + slotW * (CGFloat(idx) + 0.5)
      if let v = pt.value, v > 0 {
        let barH = max(2, CGFloat(v / yMax) * plotH)
        let barRect = CGRect(x: centerX - barW / 2, y: plotBottom - barH, width: barW, height: barH)
        fillRoundedRect(barRect, radius: min(3.5, barW / 2), color: idx == count - 1 ? PaperTheme.forest : PaperTheme.pine)
      }
      if idx % step == 0 {
        let xAttr = attributed(truncated(pt.label, maxChars: 14), font: PaperTheme.sans(7.3, weight: .regular), color: PaperTheme.inkMuted)
        let tw = singleLineWidth(xAttr)
        drawSingleLine(xAttr, x: min(plotRight - tw, max(plotLeft, centerX - tw / 2)), topY: plotBottom + 7)
      }
    }

    cursorY += cardH + 12
  }

  // MARK: KeyValue, Table, Cards, Callouts, Text & Misc Elements

  private mutating func drawKeyValue(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let items = element.props["items"]?.arrayValue ?? []
    guard !items.isEmpty else { return }
    let rowH: CGFloat = 23
    let totalH = CGFloat(items.count) * rowH
    ensureSpace(min(totalH + 12, maxSinglePageHeight))

    let rect = CGRect(x: x, y: cursorY, width: width, height: totalH)
    fillRoundedRect(rect, radius: 5, color: PaperTheme.surface)

    context.saveGState()
    addRoundedRectPath(rect, radius: 5)
    context.clip()
    var y = cursorY
    for (idx, item) in items.enumerated() {
      if idx % 2 == 1 {
        fillRect(CGRect(x: x, y: y, width: width, height: rowH), color: PaperTheme.mintWash)
      }
      if idx > 0 {
        drawLine(from: CGPoint(x: x, y: y), to: CGPoint(x: x + width, y: y), color: PaperTheme.border, width: 0.45)
      }
      let label = item["label"]?.stringValue ?? ""
      let formatted = AgentUIFormatter.format(item["value"], format: item["format"]?.stringValue, currency: item["currency"]?.stringValue)
      let color = item["tone"] == nil ? PaperTheme.forest : PaperTheme.tone(item["tone"]?.stringValue)

      drawSingleLine(attributed(label, font: PaperTheme.sans(8.8, weight: .regular), color: PaperTheme.inkSecondary),
                     x: x + 12, topY: y + 6)
      drawSingleLineRight(attributed(formatted, font: PaperTheme.sans(9, weight: .bold), color: color),
                          rightX: x + width - 12, topY: y + 6)
      y += rowH
    }
    context.restoreGState()
    strokeRoundedRect(rect, radius: 5, color: PaperTheme.border, width: 0.7)
    cursorY += totalH + 10
  }

  private mutating func drawSpecTable(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let columns = element.props["columns"]?.arrayValue ?? []
    let rows = element.props["rows"]?.arrayValue ?? []
    guard !columns.isEmpty else { return }

    if let caption = element.props["caption"]?.stringValue, !caption.isEmpty {
      ensureSpace(48)
      drawSingleLine(attributed(caption, font: PaperTheme.sans(8.8, weight: .bold), color: PaperTheme.forest),
                     x: x, topY: cursorY)
      cursorY += 15
    }

    let headerH: CGFloat = 22
    let rowH: CGFloat = 22
    let totalH = headerH + CGFloat(rows.count) * rowH
    ensureSpace(min(totalH + 12, maxSinglePageHeight))

    let firstColW = columns.count == 1 ? width : width * 0.38
    let otherColW = columns.count <= 1 ? 0 : (width - firstColW) / CGFloat(columns.count - 1)

    let tableRect = CGRect(x: x, y: cursorY, width: width, height: totalH)
    fillRoundedRect(tableRect, radius: 5, color: PaperTheme.surface)

    context.saveGState()
    addRoundedRectPath(tableRect, radius: 5)
    context.clip()
    fillRect(CGRect(x: x, y: cursorY, width: width, height: headerH), color: PaperTheme.forest)

    var colX = x
    for (idx, col) in columns.enumerated() {
      let colW = idx == 0 ? firstColW : otherColW
      let title = (col["label"]?.stringValue ?? col["key"]?.stringValue ?? "").uppercased()
      let attr = attributed(truncated(title, maxChars: 24), font: PaperTheme.sans(7.4, weight: .bold), color: PaperTheme.paper, kern: 0.6)
      if col["align"]?.stringValue?.lowercased() == "trailing" {
        drawSingleLineRight(attr, rightX: colX + colW - 8, topY: cursorY + 6.5)
      } else {
        drawSingleLine(attr, x: colX + 8, topY: cursorY + 6.5)
      }
      colX += colW
    }

    var y = cursorY + headerH
    for (rowIdx, row) in rows.enumerated() {
      let style = row["style"]?.stringValue?.lowercased() ?? "default"
      let cells = row["cells"]?.objectValue ?? [:]
      if rowIdx % 2 == 1 {
        fillRect(CGRect(x: x, y: y, width: width, height: rowH), color: PaperTheme.mintWash)
      }
      if rowIdx > 0 {
        drawLine(from: CGPoint(x: x, y: y), to: CGPoint(x: x + width, y: y), color: PaperTheme.border, width: 0.45)
      }
      var cx = x
      for (idx, col) in columns.enumerated() {
        let colW = idx == 0 ? firstColW : otherColW
        let key = col["key"]?.stringValue ?? ""
        let rawCell = cells[key]
        let value = rawCell?.objectValue?["value"] ?? rawCell
        let formatted = AgentUIFormatter.format(value, format: col["format"]?.stringValue, currency: col["currency"]?.stringValue)
        let weight: PaperTheme.SansWeight = (style == "emphasis" || style == "total") ? .bold : .regular
        let color: CGColor = style == "muted" ? PaperTheme.inkMuted : PaperTheme.ink
        let attr = attributed(truncated(formatted, maxChars: 28), font: PaperTheme.sans(8.5, weight: weight), color: color)
        if col["align"]?.stringValue?.lowercased() == "trailing" {
          drawSingleLineRight(attr, rightX: cx + colW - 8, topY: y + 6)
        } else {
          drawSingleLine(attr, x: cx + 8, topY: y + 6)
        }
        cx += colW
      }
      y += rowH
    }
    context.restoreGState()
    strokeRoundedRect(tableRect, radius: 5, color: PaperTheme.border, width: 0.7)
    cursorY += totalH + 12
  }

  private mutating func drawSpecCard(_ element: AgentUIElement, in spec: AgentUISpec, x: CGFloat, width: CGFloat, minCardHeight: CGFloat? = nil) {
    let title = element.props["title"]?.stringValue ?? ""
    let subtitle = element.props["subtitle"]?.stringValue ?? ""
    let tone = element.props["tone"]?.stringValue
    let accent = tone == nil ? PaperTheme.pine : PaperTheme.tone(tone)
    var visited = Set<String>()
    let naturalH = measureCardHeight(element, in: spec, width: width, visited: &visited)
    let cardH = max(naturalH, minCardHeight ?? 0)

    if cardH <= maxSinglePageHeight {
      ensureSpace(cardH + 12)
      let startY = cursorY
      let rect = CGRect(x: x, y: startY, width: width, height: cardH)
      fillRoundedRect(rect, radius: 6, color: PaperTheme.surface)
      strokeRoundedRect(rect, radius: 6, color: PaperTheme.border, width: 0.75)

      context.saveGState()
      addRoundedRectPath(rect, radius: 6)
      context.clip()
      fillRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 2.5), color: accent)
      context.restoreGState()

      let padX: CGFloat = 14
      let innerW = max(40, width - padX * 2)
      cursorY = startY + 12

      if !title.isEmpty {
        let titleAttr = attributed(title, font: PaperTheme.sans(9.5, weight: .bold), color: tone == nil ? PaperTheme.forest : accent)
        let th = measureText(titleAttr, width: innerW)
        drawWrappedText(titleAttr, in: CGRect(x: x + padX, y: cursorY, width: innerW, height: th))
        cursorY += th
        if !subtitle.isEmpty {
          let subAttr = attributed(subtitle, font: PaperTheme.sans(8.3, weight: .regular), color: PaperTheme.inkMuted)
          let sh = measureText(subAttr, width: innerW)
          drawWrappedText(subAttr, in: CGRect(x: x + padX, y: cursorY + 2, width: innerW, height: sh))
          cursorY += sh + 2
        }
        drawLine(from: CGPoint(x: x + padX, y: cursorY + 5), to: CGPoint(x: x + width - padX, y: cursorY + 5),
                 color: PaperTheme.border, width: 0.5)
        cursorY += 10
      }

      for childID in element.children {
        drawSpecElement(id: childID, in: spec, x: x + padX, width: innerW)
      }
      cursorY = max(cursorY + 6, startY + cardH) + 12
    } else {
      // Very tall card: render cleanly full-width across pages without clipping.
      if !title.isEmpty {
        ensureSpace(44)
        let titleAttr = attributed(title, font: PaperTheme.sans(9.5, weight: .bold), color: PaperTheme.forest)
        let th = measureText(titleAttr, width: width)
        drawWrappedText(titleAttr, in: CGRect(x: x, y: cursorY, width: width, height: th))
        cursorY += th + 3
        if !subtitle.isEmpty {
          let subAttr = attributed(subtitle, font: PaperTheme.sans(8.3, weight: .regular), color: PaperTheme.inkMuted)
          let sh = measureText(subAttr, width: width)
          drawWrappedText(subAttr, in: CGRect(x: x, y: cursorY, width: width, height: sh))
          cursorY += sh + 5
        }
      }
      for childID in element.children {
        drawSpecElement(id: childID, in: spec, x: x, width: width)
      }
    }
  }

  private mutating func drawSpecDisclosure(_ element: AgentUIElement, in spec: AgentUISpec, x: CGFloat, width: CGFloat) {
    // Expand disclosures in PDF flush-aligned with surrounding sections so nothing looks ragged.
    if let title = element.props["title"]?.stringValue, !title.isEmpty {
      let attr = attributed(title, font: PaperTheme.sans(9.4, weight: .bold), color: PaperTheme.forest)
      let h = measureText(attr, width: width)
      var visited = Set<String>()
      let firstChildH = element.children.first.map { measureSpecElement(id: $0, in: spec, width: width, visited: &visited) } ?? 0
      ensureSpace(min(h + 8 + min(firstChildH, 160), maxSinglePageHeight))
      drawWrappedText(attr, in: CGRect(x: x, y: cursorY, width: width, height: h))
      cursorY += h + 6
    }
    for childID in element.children {
      drawSpecElement(id: childID, in: spec, x: x, width: width)
    }
  }

  private mutating func drawSpecTabs(_ element: AgentUIElement, in spec: AgentUISpec, x: CGFloat, width: CGFloat) {
    let titles = element.props["tabs"]?.arrayValue?.compactMap(\.stringValue) ?? []
    for (idx, childID) in element.children.enumerated() {
      if titles.indices.contains(idx), !titles[idx].isEmpty {
        ensureSpace(36)
        drawPillBadge(titles[idx].uppercased(), leftAlignedTo: x, topY: cursorY,
                      fill: PaperTheme.badgeFill, stroke: PaperTheme.border, textColor: PaperTheme.forest)
        cursorY += 20
      }
      drawSpecElement(id: childID, in: spec, x: x, width: width)
    }
  }

  private mutating func drawSpecCallout(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let tone = element.props["tone"]?.stringValue?.lowercased() ?? "info"
    let (accent, fill, border): (CGColor, CGColor, CGColor) = switch tone {
    case "warning": (PaperTheme.caution, PaperTheme.cautionFill, PaperTheme.cautionBorder)
    case "success": (PaperTheme.pine, PaperTheme.sageTint, PaperTheme.borderStrong)
    case "tip": (PaperTheme.olive, PaperTheme.oliveFill, PaperTheme.border)
    default: (PaperTheme.info, PaperTheme.infoFill, PaperTheme.border)
    }

    let title = element.props["title"]?.stringValue ?? ""
    let text = element.props["text"]?.stringValue ?? ""
    let padLeft: CGFloat = 15
    let padRight: CGFloat = 12
    let padY: CGFloat = 10
    let innerW = width - padLeft - padRight

    let titleAttr = attributed(title, font: PaperTheme.sans(9.3, weight: .bold), color: accent)
    let th = title.isEmpty ? 0 : measureText(titleAttr, width: innerW)
    let bodyAttr = attributed(text, font: PaperTheme.sans(8.8, weight: .regular), color: PaperTheme.inkSecondary, lineSpacing: 3)
    let bh = text.isEmpty ? 0 : measureText(bodyAttr, width: innerW)

    var contentH = th + bh
    if th > 0 && bh > 0 { contentH += 3 }
    let boxH = max(24, contentH) + padY * 2
    ensureSpace(boxH + 10)

    let rect = CGRect(x: x, y: cursorY, width: width, height: boxH)
    fillRoundedRect(rect, radius: 5, color: fill)
    strokeRoundedRect(rect, radius: 5, color: border, width: 0.7)
    context.saveGState()
    addRoundedRectPath(rect, radius: 5)
    context.clip()
    fillRect(CGRect(x: rect.minX, y: rect.minY, width: 3.5, height: rect.height), color: accent)
    context.restoreGState()

    var y = cursorY + padY
    if th > 0 {
      drawWrappedText(titleAttr, in: CGRect(x: x + padLeft, y: y, width: innerW, height: th))
      y += th + (bh > 0 ? 3 : 0)
    }
    if bh > 0 {
      drawWrappedText(bodyAttr, in: CGRect(x: x + padLeft, y: y, width: innerW, height: bh))
    }
    cursorY += boxH + 10
  }

  private mutating func drawSpecHeading(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let text = element.props["text"]?.stringValue ?? ""
    guard !text.isEmpty else { return }
    let level = element.props["level"]?.intValue ?? 2
    let font = level == 1 ? PaperTheme.serif(13.5, bold: true) : PaperTheme.sans(level == 3 ? 9.5 : 10.5, weight: .bold)
    let attr = attributed(text, font: font, color: PaperTheme.forest, lineSpacing: 2.5)
    let h = measureText(attr, width: width)
    ensureSpace(h + 18)
    drawWrappedText(attr, in: CGRect(x: x, y: cursorY, width: width, height: h))
    cursorY += h + 6
  }

  private mutating func drawSpecText(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let raw = (element.props["text"]?.stringValue ?? "").replacingOccurrences(of: "**", with: "")
    guard !raw.isEmpty else { return }
    let size: CGFloat = switch element.props["size"]?.stringValue?.lowercased() {
    case "small": 8.3
    case "large": 11.5
    default: 9.2
    }
    let weight: PaperTheme.SansWeight = switch element.props["weight"]?.stringValue?.lowercased() {
    case "bold": .bold
    case "semibold": .medium
    default: .regular
    }
    let color = element.props["tone"] == nil ? PaperTheme.inkSecondary : PaperTheme.tone(element.props["tone"]?.stringValue)
    let attr = attributed(raw, font: PaperTheme.sans(size, weight: weight), color: color, lineSpacing: 3.2)
    let h = measureText(attr, width: width)
    ensureSpace(h + 8)
    drawWrappedText(attr, in: CGRect(x: x, y: cursorY, width: width, height: h))
    cursorY += h + 6
  }

  private mutating func drawSpecBadge(_ element: AgentUIElement, x: CGFloat) {
    let text = element.props["text"]?.stringValue ?? ""
    guard !text.isEmpty else { return }
    let color = PaperTheme.tone(element.props["tone"]?.stringValue)
    ensureSpace(22)
    drawPillBadge(text.uppercased(), leftAlignedTo: x, topY: cursorY,
                  fill: PaperTheme.withAlpha(color, 0.12), stroke: PaperTheme.withAlpha(color, 0.3), textColor: color)
    cursorY += 20
  }

  private mutating func drawSpecList(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let items = element.props["items"]?.arrayValue?.compactMap(\.stringValue) ?? []
    let ordered = element.props["ordered"]?.boolValue ?? false
    for (idx, item) in items.enumerated() {
      let attr = attributed(item, font: PaperTheme.sans(9.1, weight: .regular), color: PaperTheme.inkSecondary, lineSpacing: 3)
      let h = measureText(attr, width: width - 16)
      ensureSpace(h + 6)
      let marker = ordered ? "\(idx + 1)." : "•"
      drawSingleLine(attributed(marker, font: PaperTheme.sans(9.1, weight: .bold), color: PaperTheme.pine),
                     x: x + 2, topY: cursorY)
      drawWrappedText(attr, in: CGRect(x: x + 16, y: cursorY, width: width - 16, height: h))
      cursorY += h + 5
    }
    if !items.isEmpty { cursorY += 4 }
  }

  private mutating func drawSpecSteps(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let items = element.props["items"]?.arrayValue ?? []
    for (idx, item) in items.enumerated() {
      let title = "\(idx + 1). \(item["title"]?.stringValue ?? "")"
      let detail = item["detail"]?.stringValue ?? ""
      let tAttr = attributed(title, font: PaperTheme.sans(9.2, weight: .bold), color: PaperTheme.forest)
      let th = measureText(tAttr, width: width - 10)
      let dAttr = attributed(detail, font: PaperTheme.sans(8.5, weight: .regular), color: PaperTheme.inkSecondary, lineSpacing: 2.5)
      let dh = detail.isEmpty ? 0 : measureText(dAttr, width: width - 10)
      ensureSpace(th + dh + 10)
      drawWrappedText(tAttr, in: CGRect(x: x + 6, y: cursorY, width: width - 10, height: th))
      cursorY += th + 2
      if dh > 0 {
        drawWrappedText(dAttr, in: CGRect(x: x + 14, y: cursorY, width: width - 18, height: dh))
        cursorY += dh + 6
      } else {
        cursorY += 4
      }
    }
  }

  private mutating func drawSpecProgress(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let label = element.props["label"]?.stringValue ?? ""
    let val = max(0, element.props["value"]?.numberValue ?? 0)
    let total = max(0.0001, element.props["total"]?.numberValue ?? 100)
    let ratio = min(1, val / total)
    let detail = element.props["detail"]?.stringValue ?? "\(Int((ratio * 100).rounded()))%"
    ensureSpace(28)
    drawSingleLine(attributed(label, font: PaperTheme.sans(8.8, weight: .medium), color: PaperTheme.ink), x: x, topY: cursorY)
    drawSingleLineRight(attributed(detail, font: PaperTheme.sans(8.5, weight: .bold), color: PaperTheme.forest),
                        rightX: x + width, topY: cursorY)
    let barRect = CGRect(x: x, y: cursorY + 14, width: width, height: 6)
    fillRoundedRect(barRect, radius: 3, color: PaperTheme.track)
    if ratio > 0 {
      fillRoundedRect(CGRect(x: x, y: cursorY + 14, width: max(6, width * CGFloat(ratio)), height: 6), radius: 3, color: PaperTheme.pine)
    }
    cursorY += 28
  }

  private mutating func drawSpecCode(_ element: AgentUIElement, x: CGFloat, width: CGFloat) {
    let code = element.props["code"]?.stringValue ?? ""
    guard !code.isEmpty else { return }
    let attr = attributed(code, font: PaperTheme.mono(8), color: PaperTheme.ink, lineSpacing: 2.5)
    let h = measureText(attr, width: width - 18)
    ensureSpace(h + 22)
    let rect = CGRect(x: x, y: cursorY, width: width, height: h + 14)
    fillRoundedRect(rect, radius: 4, color: PaperTheme.mintWash)
    strokeRoundedRect(rect, radius: 4, color: PaperTheme.border, width: 0.6)
    drawWrappedText(attr, in: CGRect(x: x + 9, y: cursorY + 7, width: width - 18, height: h))
    cursorY += h + 22
  }

  // MARK: CoreGraphics & CoreText Primitives (Top-Down -> PDF Bottom-Left)

  private func pdfRect(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: pageHeight - rect.minY - rect.height, width: rect.width, height: rect.height)
  }

  private func pdfPoint(_ point: CGPoint) -> CGPoint {
    CGPoint(x: point.x, y: pageHeight - point.y)
  }

  private func fillRect(_ rect: CGRect, color: CGColor) {
    context.saveGState()
    context.setFillColor(color)
    context.fill(pdfRect(rect))
    context.restoreGState()
  }

  private func addRoundedRectPath(_ rect: CGRect, radius: CGFloat) {
    let r = pdfRect(rect)
    let clamped = min(radius, min(r.width, r.height) / 2)
    let path = CGPath(roundedRect: r, cornerWidth: clamped, cornerHeight: clamped, transform: nil)
    context.addPath(path)
  }

  private func fillRoundedRect(_ rect: CGRect, radius: CGFloat, color: CGColor) {
    context.saveGState()
    context.setFillColor(color)
    addRoundedRectPath(rect, radius: radius)
    context.fillPath()
    context.restoreGState()
  }

  private func strokeRoundedRect(_ rect: CGRect, radius: CGFloat, color: CGColor, width: CGFloat) {
    context.saveGState()
    context.setStrokeColor(color)
    context.setLineWidth(width)
    addRoundedRectPath(rect, radius: radius)
    context.strokePath()
    context.restoreGState()
  }

  private func drawLine(from a: CGPoint, to b: CGPoint, color: CGColor, width: CGFloat, dashed: Bool = false) {
    context.saveGState()
    context.setStrokeColor(color)
    context.setLineWidth(width)
    if dashed { context.setLineDash(phase: 0, lengths: [3, 3]) }
    context.move(to: pdfPoint(a))
    context.addLine(to: pdfPoint(b))
    context.strokePath()
    context.restoreGState()
  }

  private func drawPolyline(_ points: [CGPoint], color: CGColor, width: CGFloat) {
    guard points.count > 1 else { return }
    context.saveGState()
    context.setStrokeColor(color)
    context.setLineWidth(width)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: pdfPoint(points[0]))
    for pt in points.dropFirst() {
      context.addLine(to: pdfPoint(pt))
    }
    context.strokePath()
    context.restoreGState()
  }

  private func drawAreaFill(points: [CGPoint], baselineY: CGFloat, topColor: CGColor, bottomColor: CGColor) {
    guard let first = points.first, let last = points.last, points.count > 1 else { return }
    context.saveGState()
    let path = CGMutablePath()
    path.move(to: pdfPoint(CGPoint(x: first.x, y: baselineY)))
    for pt in points {
      path.addLine(to: pdfPoint(pt))
    }
    path.addLine(to: pdfPoint(CGPoint(x: last.x, y: baselineY)))
    path.closeSubpath()
    context.addPath(path)
    context.clip()

    let topY = points.map(\.y).min() ?? baselineY
    let space = CGColorSpaceCreateDeviceRGB()
    if let gradient = CGGradient(colorsSpace: space, colors: [topColor, bottomColor] as CFArray, locations: [0, 1]) {
      context.setAlpha(0.75)
      context.drawLinearGradient(gradient,
                                 start: pdfPoint(CGPoint(x: first.x, y: topY)),
                                 end: pdfPoint(CGPoint(x: first.x, y: baselineY)),
                                 options: [])
    }
    context.restoreGState()
  }

  private func drawCircle(center: CGPoint, radius: CGFloat, fill: CGColor) {
    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    context.saveGState()
    context.setFillColor(fill)
    context.fillEllipse(in: pdfRect(rect))
    context.restoreGState()
  }

  private func strokeCircle(center: CGPoint, radius: CGFloat, color: CGColor, width: CGFloat) {
    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    context.saveGState()
    context.setStrokeColor(color)
    context.setLineWidth(width)
    context.strokeEllipse(in: pdfRect(rect))
    context.restoreGState()
  }

  private func drawCheckmark(center: CGPoint, size: CGFloat, color: CGColor) {
    let pts = [
      CGPoint(x: center.x - size * 0.45, y: center.y + size * 0.02),
      CGPoint(x: center.x - size * 0.12, y: center.y + size * 0.36),
      CGPoint(x: center.x + size * 0.48, y: center.y - size * 0.34),
    ]
    drawPolyline(pts, color: color, width: 1.55)
  }

  private func drawExclamation(center: CGPoint, size: CGFloat, color: CGColor) {
    drawLine(from: CGPoint(x: center.x, y: center.y - size * 0.42),
             to: CGPoint(x: center.x, y: center.y + size * 0.10),
             color: color, width: 1.55)
    drawCircle(center: CGPoint(x: center.x, y: center.y + size * 0.36), radius: 1.0, fill: color)
  }

  private func drawPillBadge(_ text: String, leftAlignedTo x: CGFloat, topY: CGFloat,
                             fill: CGColor, stroke: CGColor, textColor: CGColor) {
    let attr = attributed(text, font: PaperTheme.sans(6.8, weight: .bold), color: textColor, kern: 0.7)
    let w = singleLineWidth(attr) + 14
    let h: CGFloat = 15
    let rect = CGRect(x: x, y: topY, width: w, height: h)
    fillRoundedRect(rect, radius: h / 2, color: fill)
    strokeRoundedRect(rect, radius: h / 2, color: stroke, width: 0.6)
    drawSingleLine(attr, x: x + 7, topY: topY + 3.2)
  }

  private func drawPillBadge(_ text: String, rightAlignedTo rightX: CGFloat, topY: CGFloat,
                             fill: CGColor, stroke: CGColor, textColor: CGColor) {
    let attr = attributed(text, font: PaperTheme.sans(6.8, weight: .bold), color: textColor, kern: 0.7)
    let w = singleLineWidth(attr) + 14
    drawPillBadge(text, leftAlignedTo: rightX - w, topY: topY, fill: fill, stroke: stroke, textColor: textColor)
  }

  // MARK: Text Measurement & Drawing

  private func attributed(_ text: String, font: CTFont, color: CGColor, lineSpacing: CGFloat = 2, kern: CGFloat = 0) -> NSAttributedString {
    var spacing = lineSpacing
    var alignment = CTTextAlignment.left
    let paragraph: CTParagraphStyle = withUnsafePointer(to: &spacing) { spacingPtr in
      withUnsafePointer(to: &alignment) { alignmentPtr in
        let settings: [CTParagraphStyleSetting] = [
          CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: spacingPtr),
          CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignmentPtr),
        ]
        return CTParagraphStyleCreate(settings, settings.count)
      }
    }
    var attrs: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
      NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
    ]
    if kern != 0 {
      attrs[NSAttributedString.Key(kCTKernAttributeName as String)] = kern
    }
    return NSAttributedString(string: text, attributes: attrs)
  }

  private func singleLineWidth(_ attr: NSAttributedString) -> CGFloat {
    let line = CTLineCreateWithAttributedString(attr)
    return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
  }

  private func drawSingleLine(_ attr: NSAttributedString, x: CGFloat, topY: CGFloat) {
    let line = CTLineCreateWithAttributedString(attr)
    var ascent: CGFloat = 0
    CTLineGetTypographicBounds(line, &ascent, nil, nil)
    context.saveGState()
    context.textMatrix = .identity
    context.textPosition = CGPoint(x: x, y: pageHeight - (topY + ascent))
    CTLineDraw(line, context)
    context.restoreGState()
  }

  private func drawSingleLineRight(_ attr: NSAttributedString, rightX: CGFloat, topY: CGFloat) {
    let w = singleLineWidth(attr)
    drawSingleLine(attr, x: rightX - w, topY: topY)
  }

  private func measureText(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
    guard attr.length > 0 else { return 0 }
    let framesetter = CTFramesetterCreateWithAttributedString(attr)
    let size = CTFramesetterSuggestFrameSizeWithConstraints(
      framesetter,
      CFRange(location: 0, length: attr.length),
      nil,
      CGSize(width: max(10, width), height: CGFloat.greatestFiniteMagnitude),
      nil
    )
    return ceil(size.height) + 2
  }

  private func drawWrappedText(_ attr: NSAttributedString, in rect: CGRect) {
    guard attr.length > 0 else { return }
    let framesetter = CTFramesetterCreateWithAttributedString(attr)
    let path = CGPath(rect: pdfRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + 4)), transform: nil)
    let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: attr.length), path, nil)
    context.saveGState()
    context.textMatrix = .identity
    CTFrameDraw(frame, context)
    context.restoreGState()
  }

  // MARK: Formatting & Axis Helpers

  private func truncated(_ text: String, maxChars: Int) -> String {
    guard text.count > maxChars else { return text }
    return String(text.prefix(maxChars - 1)) + "…"
  }

  private func niceTicks(maxValue: Double, desiredCount: Int) -> [Double] {
    guard maxValue > 0 else { return [0, 1] }
    let roughStep = maxValue / Double(max(1, desiredCount))
    let magnitude = pow(10, floor(log10(roughStep)))
    let normalized = roughStep / magnitude
    let niceFactor: Double = if normalized <= 1 {
      1
    } else if normalized <= 2 {
      2
    } else if normalized <= 2.5 {
      2.5
    } else if normalized <= 5 {
      5
    } else {
      10
    }
    let step = niceFactor * magnitude
    let top = ceil(maxValue / step) * step
    var ticks: [Double] = []
    var current = 0.0
    while current <= top + step * 0.001 {
      ticks.append(current)
      current += step
    }
    return ticks
  }

  private func compactAxisLabel(_ value: Double, format: String?, currency: String?) -> String {
    if (format == nil || format == "number" || format == "text"), abs(value) >= 10_000 {
      return value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }
    return AgentUIFormatter.format(.number(value), format: format, currency: currency)
  }
}
