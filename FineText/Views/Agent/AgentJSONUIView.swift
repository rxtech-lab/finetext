#if os(macOS)
import AppKit
#else
import UIKit
#endif
import RxAgentSDK
import SwiftUI

/// Local interactive state for a single rendered `AgentUISpec` tree.
@MainActor @Observable final class AgentUIState {
  private(set) var spec: AgentUISpec
  var values: [String: AgentUIValue] = [:]
  var activePresentationID: String?
  var statusBanner: (message: String, isError: Bool)?
  var selectedTabs: [String: Int] = [:]
  var disclosures: [String: Bool] = [:]

  init(spec: AgentUISpec) {
    self.spec = spec
    seedDefaults()
  }

  /// Live components refill their numbers. Keep what the user typed or opened.
  func update(_ next: AgentUISpec) {
    let added = Set(next.elements.keys).subtracting(spec.elements.keys)
    spec = next
    if !added.isEmpty { seedDefaults(onlyIDs: added) }
  }

  func seedDefaults(onlyIDs: Set<String>? = nil) {
    for (id, element) in spec.elements {
      if let onlyIDs, !onlyIDs.contains(id) { continue }
      let key = fieldKey(for: id, element: element)
      switch element.type {
      case .textField, .textEditor:
        values[key] = .string(element.props["value"]?.stringValue ?? "")
      case .toggle:
        values[key] = .bool(element.props["value"]?.boolValue ?? false)
      case .picker:
        let options = element.props["options"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let initial = element.props["value"]?.stringValue ?? options.first ?? ""
        values[key] = .string(initial)
      case .slider:
        let minVal = element.props["min"]?.numberValue ?? 0
        values[key] = .number(element.props["value"]?.numberValue ?? minVal)
      case .disclosure:
        disclosures[id] = element.props["expanded"]?.boolValue ?? false
      default:
        break
      }
    }
  }

  func fieldKey(for id: String, element: AgentUIElement) -> String {
    if let name = element.props["name"]?.stringValue, !name.isEmpty { return name }
    return id
  }

  func stringBinding(for id: String, element: AgentUIElement) -> Binding<String> {
    let key = fieldKey(for: id, element: element)
    return Binding(
      get: { self.values[key]?.stringValue ?? "" },
      set: { self.values[key] = .string($0) }
    )
  }

  func boolBinding(for id: String, element: AgentUIElement) -> Binding<Bool> {
    let key = fieldKey(for: id, element: element)
    return Binding(
      get: { self.values[key]?.boolValue ?? false },
      set: { self.values[key] = .bool($0) }
    )
  }

  func numberBinding(for id: String, element: AgentUIElement) -> Binding<Double> {
    let key = fieldKey(for: id, element: element)
    let fallback = element.props["min"]?.numberValue ?? 0
    return Binding(
      get: { self.values[key]?.numberValue ?? fallback },
      set: { self.values[key] = .number($0) }
    )
  }

  func isVisible(_ element: AgentUIElement) -> Bool {
    guard let rule = element.props["visibleWhen"]?.objectValue,
          let name = rule["name"]?.stringValue,
          let expected = rule["equals"] else {
      return true
    }
    return values[name] == expected
  }

  func perform(_ action: AgentUIValue?, enclosingFormID: String?) {
    guard let obj = action?.objectValue, let type = obj["type"]?.stringValue else { return }
    switch type {
    case "present":
      if let target = obj["target"]?.stringValue, spec.elements[target] != nil {
        activePresentationID = target
      }
    case "dismiss":
      activePresentationID = nil
    case "set":
      if let name = obj["name"]?.stringValue, let val = obj["value"] {
        values[name] = val
      }
    case "reset":
      let target = obj["target"]?.stringValue ?? enclosingFormID
      if let target {
        seedDefaults(onlyIDs: Set(spec.descendantIDs(from: target)))
      } else {
        seedDefaults()
      }
      showBanner("Values reset", isError: false)
    case "submit":
      let target = obj["target"]?.stringValue ?? enclosingFormID
      let scopedIDs = target.map { Set(spec.descendantIDs(from: $0)) }
      var missing: [String] = []
      for (id, element) in spec.elements {
        if let scopedIDs, !scopedIDs.contains(id) { continue }
        guard element.type == .textField || element.type == .textEditor,
              element.props["required"]?.boolValue == true else { continue }
        let key = fieldKey(for: id, element: element)
        if (values[key]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          missing.append(element.props["label"]?.stringValue ?? key)
        }
      }
      if !missing.isEmpty {
        showBanner("Required: \(missing.joined(separator: ", "))", isError: true)
      } else {
        showBanner("Captured form input locally", isError: false)
      }
    default:
      break
    }
  }

  func showBanner(_ message: String, isError: Bool) {
    statusBanner = (message, isError)
    Task {
      try? await Task.sleep(for: .seconds(2.2))
      if statusBanner?.message == message {
        statusBanner = nil
      }
    }
  }
}

/// Renders a validated `AgentUICard` either inline in the chat transcript or as a reopenable dialog card.
struct AgentUICardView: View {
  let card: AgentUICard
  let onOpenDialog: (AgentUICard) -> Void

  var body: some View {
    if card.presentation == .dialog {
      Button {
        onOpenDialog(card)
      } label: {
        HStack(spacing: 12) {
          Image(systemName: "rectangle.on.rectangle.angled")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .frame(width: 34, height: 34)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
          VStack(alignment: .leading, spacing: 2) {
            Text(card.title ?? "Interactive View")
              .font(.callout.weight(.semibold))
              .foregroundStyle(.primary)
            if let summary = card.summary, !summary.isEmpty {
              Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }
          }
          Spacer(minLength: 8)
          Text("Open")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
          Image(systemName: "chevron.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(maxWidth: 460, alignment: .leading)
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12)))
      }
      .buttonStyle(.plain)
    } else {
      VStack(alignment: .leading, spacing: 10) {
        if let title = card.title, !title.isEmpty {
          HStack(spacing: 8) {
            Text(title)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
            Spacer()
            Button {
              onOpenDialog(card)
            } label: {
              Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Expand view")
          }
        }
        AgentLiveUIView(spec: card.spec)
        if let id = card.insightComponentID { AddInsightComponentButton(componentID: id) }
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator.opacity(0.65)))
    }
  }
}

/// A conversation that moves each prompt to the top when it's sent, with its reply below.
struct AgentTranscript<Row: View, Live: View>: View {
  let messages: [AgentMessage]
  let spacing: CGFloat
  let insets: EdgeInsets
  @ViewBuilder let row: (AgentMessage) -> Row
  /// The reply being written, after the latest prompt.
  @ViewBuilder let live: Live
  @State private var viewport: CGFloat = 0
  @State private var position = ScrollPosition(idType: UUID.self)
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// A prompt and everything until the next one.
  private struct Exchange: Identifiable {
    let id: UUID
    var messages: [AgentMessage]
  }

  private var exchanges: [Exchange] {
    messages.reduce(into: []) { result, message in
      if message.role == .user || result.isEmpty {
        result.append(Exchange(id: message.id, messages: [message]))
      } else {
        result[result.count - 1].messages.append(message)
      }
    }
  }

  var body: some View {
    let exchanges = exchanges
    let latest = exchanges.last?.id
    ScrollView {
      // Not lazy: estimated heights leave a new prompt short of the top after a long reply.
      VStack(alignment: .leading, spacing: 0) {
        ForEach(exchanges) { exchange in
          VStack(alignment: .leading, spacing: spacing) {
            ForEach(exchange.messages) { row($0) }
            if exchange.id == latest { live }
          }
          .padding(.top, insets.top)
          // The latest exchange fills the view, so its prompt can reach the top.
          .frame(minHeight: exchange.id == latest ? max(0, viewport - insets.bottom) : nil, alignment: .top)
        }
      }
      .scrollTargetLayout()
      .padding(EdgeInsets(top: 0, leading: insets.leading, bottom: insets.bottom, trailing: insets.trailing))
      // A wide card must not push the rest of the conversation past the edge.
      .containerRelativeFrame(.horizontal)
    }
    .scrollPosition($position)
    .scrollDismissesKeyboard(.interactively)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
    .onChange(of: latest, initial: true) { old, id in
      guard let id else { return }
      let animated = old != nil && old != id && !reduceMotion
      Task { withAnimation(animated ? .snappy : nil) { position.scrollTo(id: id, anchor: .top) } }
    }
  }
}

/// An assistant message. Its questions and `show_ui` views open in a sheet; other tools use the standard rows.
struct AgentReplyView: View {
  let message: AgentMessage
  let onOpen: (AgentUICard) -> Void

  private enum Part: Identifiable {
    case message(id: String, AgentMessage)
    case view(AgentToolCall, AgentUICard)

    var id: String {
      switch self {
      case .message(let id, _): id
      case .view(let call, _): "view-\(call.id)"
      }
    }
  }

  private var parts: [Part] {
    var parts: [Part] = []
    var blocks: [AgentBlock] = []
    func flush(last: Bool) {
      defer { blocks = [] }
      let hasContent = blocks.contains { $0.text?.trimmed.isEmpty != true }
      guard let first = blocks.first?.id ?? (last && message.error != nil ? "error" : nil), hasContent || last && message.error != nil else { return }
      var part = message.withToolTitles(blocks)
      if !last {
        part.isStreaming = false
        part.error = nil
      }
      parts.append(.message(id: first, part))
    }
    for block in message.blocks {
      if let call = block.toolCall, let card = call.uiCard {
        flush(last: false)
        parts.append(.view(call, card))
      } else {
        blocks.append(block)
      }
    }
    flush(last: true)
    return parts
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(parts) { part in
        switch part {
        case .message(_, let message): AgentMessageRow(item: .message(message))
        case .view(let call, let card): AgentViewToolRow(call: call, card: card) { onOpen(card) }
        }
      }
    }
  }
}

/// Matches the standard tool row, but opens what the user saw instead of the tool's JSON.
private struct AgentViewToolRow: View {
  let call: AgentToolCall
  let card: AgentUICard
  let onOpen: () -> Void
  @Environment(\.agentTheme) private var theme

  var body: some View {
    let isQuestion = MCPToolName.bare(call.name) == "ask_user"
    let shape = RoundedRectangle(cornerRadius: theme.cornerRadius)
    Button(action: onOpen) {
      HStack(spacing: 8) {
        Image(systemName: isQuestion ? "questionmark.bubble" : card.insightComponentID != nil ? "chart.bar.xaxis" : "rectangle.on.rectangle")
          .foregroundStyle(theme.accent)
          .frame(width: 16)
        Text(AgentToolTitle.title(call.name))
          .fontWeight(.medium)
          .foregroundStyle(theme.assistantText)
          .fixedSize()
        if let detail = isQuestion ? card.summary : card.title {
          Text(detail).truncationMode(.tail)
        }
        Spacer(minLength: 0)
        if call.isError {
          Image(systemName: "xmark.circle.fill").foregroundStyle(theme.danger).accessibilityLabel("Failed")
        } else if call.isComplete {
          Image(systemName: "checkmark.circle").foregroundStyle(.green).accessibilityLabel("Completed")
        } else {
          ProgressView().controlSize(.small)
        }
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
      }
      .font(.system(size: 12))
      .foregroundStyle(theme.secondaryText)
      .lineLimit(1)
      .padding(.horizontal, 10)
      .padding(.vertical, 8)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .background(theme.toolChrome, in: shape)
    .overlay { shape.strokeBorder(theme.toolBorder, lineWidth: 1) }
    .accessibilityIdentifier("tool-view-\(MCPToolName.bare(call.name))")
  }
}

/// Full-height macOS sheet wrapper for presenting an `AgentUICard` in dialog/expanded mode.
struct AgentUIDialogSheet: View {
  let card: AgentUICard
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(card.title ?? "Agent View")
          .font(.headline)
        Spacer()
        Button("Done") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
      .padding(18)
      Divider()
      ScrollView {
        AgentLiveUIView(spec: card.spec)
          .padding(20)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      if let id = card.insightComponentID {
        Divider()
        AddInsightComponentButton(componentID: id).padding(14)
      }
    }
    #if os(macOS)
    .frame(minWidth: 560, idealWidth: 680, maxWidth: .infinity, minHeight: 500, idealHeight: 620, maxHeight: .infinity)
    #endif
  }
}

/// Answers any `$query` values from the published posts, then renders the spec.
struct AgentLiveUIView: View {
  @Environment(StudioController.self) private var studio
  let spec: AgentUISpec

  var body: some View {
    if spec.hasInsightQueries {
      AgentJSONUIView(spec: spec.filled(with: studio.insights.dataset(for: studio.publishedPosts), scope: studio.insights.scope).spec)
    } else {
      AgentJSONUIView(spec: spec)
    }
  }
}

/// The agent only prepares a component. This puts it on the dashboard.
private struct AddInsightComponentButton: View {
  @Environment(StudioController.self) private var studio
  let componentID: String

  var body: some View {
    let added = studio.insights.contains(componentID)
    HStack {
      if let component = studio.insights.createdComponent(componentID) {
        Button(added ? "Added to Insights" : "Add to Insights", systemImage: added ? "checkmark" : "plus") {
          studio.insights.add(component)
          studio.showOverlay("Added “\(component.title)” to Insights", symbol: "rectangle.badge.plus")
        }
        .buttonStyle(.borderedProminent)
        .disabled(added)
        .accessibilityIdentifier("insights.addCreated")
      } else {
        Text("This component was deleted.").font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
  }
}

/// Native SwiftUI renderer for a validated `AgentUISpec` tree.
struct AgentJSONUIView: View {
  let spec: AgentUISpec
  @State private var state: AgentUIState
  @Environment(\.agentUIFillsCard) private var fillsCard

  init(spec: AgentUISpec) {
    self.spec = spec
    _state = State(initialValue: AgentUIState(spec: spec))
  }

  private var presentedElement: (id: String, element: AgentUIElement)? {
    guard let id = state.activePresentationID, let element = spec.elements[id] else { return nil }
    return (id, element)
  }

  private var isSheetPresented: Binding<Bool> {
    Binding(
      get: {
        guard let el = presentedElement?.element else { return false }
        return el.type == .sheet || el.type == .dialog
      },
      set: { if !$0 { state.activePresentationID = nil } }
    )
  }

  private var isAlertPresented: Binding<Bool> {
    Binding(
      get: { presentedElement?.element.type == .alert },
      set: { if !$0 { state.activePresentationID = nil } }
    )
  }

  private var isConfirmationPresented: Binding<Bool> {
    Binding(
      get: { presentedElement?.element.type == .confirmationDialog },
      set: { if !$0 { state.activePresentationID = nil } }
    )
  }

  var body: some View {
    AgentUIElementView(elementID: spec.root, state: state, enclosingFormID: nil)
      .frame(maxWidth: .infinity, maxHeight: fillsCard ? .infinity : nil, alignment: .topLeading)
      .onChange(of: spec) { state.update(spec) }
      .overlay(alignment: .bottom) {
        if let presented = presentedElement, presented.element.type == .overlay {
          overlayCard(id: presented.id, element: presented.element)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let banner = state.statusBanner {
          HStack(spacing: 8) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
              .foregroundStyle(banner.isError ? .red : .green)
            Text(banner.message)
              .font(.caption.weight(.medium))
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 7)
          .background(.regularMaterial, in: Capsule())
          .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.75))
          .padding(.bottom, 4)
          .transition(.move(edge: .bottom).combined(with: .opacity))
        }
      }
      .animation(.snappy(duration: 0.2), value: state.activePresentationID)
      .animation(.snappy(duration: 0.2), value: state.statusBanner?.message)
      .sheet(isPresented: isSheetPresented) {
        if let presented = presentedElement {
          VStack(spacing: 0) {
            HStack {
              Text(presented.element.props["title"]?.stringValue ?? "Details")
                .font(.headline)
              Spacer()
              Button("Done") { state.activePresentationID = nil }
                .keyboardShortcut(.cancelAction)
            }
            .padding(18)
            Divider()
            ScrollView {
              VStack(alignment: .leading, spacing: 12) {
                ForEach(presented.element.children, id: \.self) { childID in
                  AgentUIElementView(elementID: childID, state: state, enclosingFormID: nil)
                }
              }
              .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
          #if os(macOS)
          .frame(minWidth: 460, idealWidth: 540, maxWidth: .infinity, minHeight: 420, idealHeight: 520, maxHeight: .infinity)
          #endif
        }
      }
      .alert(
        presentedElement?.element.props["title"]?.stringValue ?? "Notice",
        isPresented: isAlertPresented
      ) {
        if let el = presentedElement?.element {
          let label = el.props["confirmLabel"]?.stringValue ?? "OK"
          let destructive = el.props["destructive"]?.boolValue ?? false
          Button(label, role: destructive ? .destructive : nil) {
            let action = el.props["confirmAction"]
            state.activePresentationID = nil
            state.perform(action, enclosingFormID: nil)
          }
          Button("Cancel", role: .cancel) { state.activePresentationID = nil }
        }
      } message: {
        Text(presentedElement?.element.props["message"]?.stringValue ?? "")
      }
      .confirmationDialog(
        presentedElement?.element.props["title"]?.stringValue ?? "Confirm",
        isPresented: isConfirmationPresented
      ) {
        if let el = presentedElement?.element {
          let label = el.props["confirmLabel"]?.stringValue ?? "Confirm"
          let destructive = el.props["destructive"]?.boolValue ?? false
          Button(label, role: destructive ? .destructive : nil) {
            let action = el.props["confirmAction"]
            state.activePresentationID = nil
            state.perform(action, enclosingFormID: nil)
          }
        }
      } message: {
        Text(presentedElement?.element.props["message"]?.stringValue ?? "")
      }
  }

  private func overlayCard(id: String, element: AgentUIElement) -> some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        if let title = element.props["title"]?.stringValue, !title.isEmpty {
          Text(title).font(.caption.weight(.semibold))
        }
        ForEach(element.children, id: \.self) { childID in
          AgentUIElementView(elementID: childID, state: state, enclosingFormID: nil)
        }
      }
      Button {
        state.activePresentationID = nil
      } label: {
        Image(systemName: "xmark.circle.fill")
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
  }
}

private struct AgentUIElementView: View {
  let elementID: String
  @Bindable var state: AgentUIState
  let enclosingFormID: String?
  @Environment(\.agentUIFillsCard) private var fillsCard
  @Environment(\.agentUIInCard) private var inCard

  var body: some View {
    if let element = state.spec.elements[elementID], state.isVisible(element) {
      render(element)
    }
  }

  @ViewBuilder
  private func render(_ element: AgentUIElement) -> some View {
    switch element.type {
    case .stack:
      stackView(element)
    case .grid:
      gridView(element)
    case .card:
      cardView(element)
    case .disclosure:
      disclosureView(element)
    case .tabs:
      tabsView(element)
    case .form:
      formView(element)
    case .sheet, .dialog, .overlay, .alert, .confirmationDialog:
      EmptyView()
    case .heading:
      headingView(element)
    case .text:
      textView(element)
    case .badge:
      badgeView(element)
    case .stat:
      statView(element)
    case .callout:
      calloutView(element)
    case .keyValue:
      keyValueView(element)
    case .list:
      listView(element)
    case .steps:
      stepsView(element)
    case .table:
      tableView(element)
    case .barChart:
      barChartView(element)
    case .columnChart:
      chartView(element, style: .columns)
    case .lineChart:
      chartView(element, style: .line)
    case .progress:
      progressView(element)
    case .code:
      codeView(element)
    case .divider:
      Divider()
    case .link:
      linkView(element)
    case .image:
      imageView(element)
    case .gallery:
      galleryView(element)
    case .button:
      buttonView(element)
    case .textField:
      textFieldView(element)
    case .textEditor:
      textEditorView(element)
    case .toggle:
      toggleView(element)
    case .picker:
      pickerView(element)
    case .slider:
      sliderView(element)
    }
  }

  // MARK: - Containers

  private func spacing(for gap: String?) -> CGFloat {
    switch gap?.lowercased() {
    case "none": 0
    case "small": 6
    case "large": 16
    default: 10
    }
  }

  @ViewBuilder
  private func stackView(_ element: AgentUIElement) -> some View {
    let gap = spacing(for: element.props["gap"]?.stringValue)
    let horizontal = element.props["direction"]?.stringValue?.lowercased() == "horizontal"
    if horizontal {
      HStack(alignment: .top, spacing: gap) {
        ForEach(element.children, id: \.self) { childID in
          AgentUIElementView(elementID: childID, state: state, enclosingFormID: enclosingFormID)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      VStack(alignment: .leading, spacing: gap) {
        ForEach(element.children, id: \.self) { childID in
          AgentUIElementView(elementID: childID, state: state, enclosingFormID: enclosingFormID)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func gridView(_ element: AgentUIElement) -> some View {
    let cols = min(4, max(1, element.props["columns"]?.intValue ?? 2))
    let items = Array(repeating: GridItem(.flexible(minimum: 110), spacing: 10, alignment: .top), count: cols)
    return LazyVGrid(columns: items, alignment: .leading, spacing: 10) {
      ForEach(element.children, id: \.self) { childID in
        AgentUIElementView(elementID: childID, state: state, enclosingFormID: enclosingFormID)
      }
    }
  }

  private func cardView(_ element: AgentUIElement) -> some View {
    let tone = toneColor(element.props["tone"]?.stringValue)
    return VStack(alignment: .leading, spacing: 8) {
      if let title = element.props["title"]?.stringValue, !title.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.callout.weight(.semibold))
          if let subtitle = element.props["subtitle"]?.stringValue, !subtitle.isEmpty {
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      ForEach(element.children, id: \.self) { childID in
        AgentUIElementView(elementID: childID, state: state, enclosingFormID: enclosingFormID)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tone.opacity(element.props["tone"] == nil ? 0.04 : 0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tone.opacity(element.props["tone"] == nil ? 0.14 : 0.3)))
  }

  private func disclosureView(_ element: AgentUIElement) -> some View {
    let binding = Binding(
      get: { state.disclosures[elementID] ?? (element.props["expanded"]?.boolValue ?? false) },
      set: { state.disclosures[elementID] = $0 }
    )
    return DisclosureGroup(element.props["title"]?.stringValue ?? "Details", isExpanded: binding) {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(element.children, id: \.self) { childID in
          AgentUIElementView(elementID: childID, state: state, enclosingFormID: enclosingFormID)
        }
      }
      .padding(.top, 6)
    }
  }

  private func tabsView(_ element: AgentUIElement) -> some View {
    let titles = element.props["tabs"]?.arrayValue?.compactMap(\.stringValue) ?? []
    let selection = Binding(
      get: { min(max(0, state.selectedTabs[elementID] ?? 0), max(0, titles.count - 1)) },
      set: { state.selectedTabs[elementID] = $0 }
    )
    return VStack(alignment: .leading, spacing: 10) {
      if !titles.isEmpty {
        Picker("", selection: selection) {
          ForEach(titles.indices, id: \.self) { idx in
            Text(titles[idx]).tag(idx)
          }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
      }
      if element.children.indices.contains(selection.wrappedValue) {
        AgentUIElementView(elementID: element.children[selection.wrappedValue], state: state, enclosingFormID: enclosingFormID)
      }
    }
  }

  private func formView(_ element: AgentUIElement) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if let title = element.props["title"]?.stringValue, !title.isEmpty {
        Text(title).font(.callout.weight(.semibold))
      }
      ForEach(element.children, id: \.self) { childID in
        AgentUIElementView(elementID: childID, state: state, enclosingFormID: elementID)
      }
    }
    .padding(12)
    .background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6)))
  }

  // MARK: - Leaves

  private func headingView(_ element: AgentUIElement) -> some View {
    let text = element.props["text"]?.stringValue ?? ""
    let level = element.props["level"]?.intValue ?? 2
    let font: Font = switch level {
    case 1: .title3.bold()
    case 3: .callout.weight(.semibold)
    default: .headline
    }
    return Text(text).font(font).textSelection(.enabled)
  }

  private func textView(_ element: AgentUIElement) -> some View {
    let raw = element.props["text"]?.stringValue ?? ""
    let size = element.props["size"]?.stringValue?.lowercased()
    let weight = element.props["weight"]?.stringValue?.lowercased()
    let font: Font = switch size {
    case "small": .caption
    case "large": .title3
    default: .callout
    }
    let fontWeight: Font.Weight = switch weight {
    case "bold": .bold
    case "semibold": .semibold
    default: .regular
    }
    let attributed = (try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(raw)
    return Text(attributed)
      .font(font)
      .fontWeight(fontWeight)
      .foregroundStyle(textToneColor(element.props["tone"]?.stringValue))
      .textSelection(.enabled)
  }

  private func badgeView(_ element: AgentUIElement) -> some View {
    let text = element.props["text"]?.stringValue ?? ""
    let color = toneColor(element.props["tone"]?.stringValue)
    return Text(text)
      .font(.caption.weight(.semibold))
      .foregroundStyle(color)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(color.opacity(0.14), in: Capsule())
  }

  private func statView(_ element: AgentUIElement) -> some View {
    let label = element.props["label"]?.stringValue ?? ""
    let formatted = AgentUIFormatter.format(
      element.props["value"],
      format: element.props["format"]?.stringValue,
      currency: element.props["currency"]?.stringValue
    )
    let detail = element.props["detail"]?.stringValue
    let color = toneColor(element.props["tone"]?.stringValue)
    // Only a card holding nothing but this number leaves the title and background to the card.
    let plain = fillsCard && state.spec.root == elementID
    return VStack(alignment: .leading, spacing: plain ? 2 : 4) {
      if !label.isEmpty {
        Text(label)
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
      }
      Text(formatted)
        .font(plain ? .title.weight(.semibold) : .title3.bold())
        .foregroundStyle(element.props["tone"] == nil ? .primary : color)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .textSelection(.enabled)
      if let detail, !detail.isEmpty {
        Text(detail)
          .font(plain ? .caption : .caption2)
          .foregroundStyle(.secondary)
          .lineLimit(plain ? 1 : nil)
          .minimumScaleFactor(plain ? 0.75 : 1)
      }
      if let trend = element.props["trend"]?.arrayValue, trend.count > 1 {
        AgentUIChartView(items: trend, style: .spark, format: element.props["format"]?.stringValue,
                         currency: element.props["currency"]?.stringValue).padding(.top, 4)
      }
    }
    .padding(plain ? 0 : 11)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(color.opacity(plain ? 0 : 0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private func chartView(_ element: AgentUIElement, style: AgentUIChartView.Style) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if let title = element.props["title"]?.stringValue, !title.isEmpty {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      }
      AgentUIChartView(items: element.props["items"]?.arrayValue ?? [], style: style, format: element.props["format"]?.stringValue,
                       currency: element.props["currency"]?.stringValue, valueLabel: element.props["valueLabel"]?.stringValue)
    }
  }

  private func calloutView(_ element: AgentUIElement) -> some View {
    let tone = element.props["tone"]?.stringValue?.lowercased() ?? "info"
    let (icon, color): (String, Color) = switch tone {
    case "tip": ("lightbulb.fill", .purple)
    case "warning": ("exclamationmark.triangle.fill", .orange)
    case "success": ("checkmark.circle.fill", .green)
    default: ("info.circle.fill", .blue)
    }
    return HStack(alignment: .top, spacing: 10) {
      Image(systemName: icon)
        .foregroundStyle(color)
        .padding(.top, 2)
      VStack(alignment: .leading, spacing: 3) {
        if let title = element.props["title"]?.stringValue, !title.isEmpty {
          Text(title).font(.callout.weight(.semibold))
        }
        if let text = element.props["text"]?.stringValue, !text.isEmpty {
          Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
      }
    }
    .padding(11)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(color.opacity(0.25)))
  }

  private func keyValueView(_ element: AgentUIElement) -> some View {
    let items = element.props["items"]?.arrayValue ?? []
    return VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          Text(item["label"]?.stringValue ?? "")
            .font(.callout)
            .foregroundStyle(.secondary)
          Spacer(minLength: 8)
          Text(AgentUIFormatter.format(item["value"], format: item["format"]?.stringValue, currency: item["currency"]?.stringValue))
            .font(.callout.weight(.medium).monospacedDigit())
            .foregroundStyle(textToneColor(item["tone"]?.stringValue))
            .multilineTextAlignment(.trailing)
            .textSelection(.enabled)
        }
      }
    }
  }

  private func listView(_ element: AgentUIElement) -> some View {
    let items = element.props["items"]?.arrayValue?.compactMap(\.stringValue) ?? []
    let ordered = element.props["ordered"]?.boolValue ?? false
    return VStack(alignment: .leading, spacing: 5) {
      ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(ordered ? "\(idx + 1)." : "•")
            .font(.callout.weight(.semibold).monospacedDigit())
            .foregroundStyle(.secondary)
          Text(item)
            .font(.callout)
            .textSelection(.enabled)
        }
      }
    }
  }

  private func stepsView(_ element: AgentUIElement) -> some View {
    let items = element.props["items"]?.arrayValue ?? []
    return VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
        let status = item["status"]?.stringValue?.lowercased() ?? "pending"
        let (symbol, color): (String, Color) = switch status {
        case "done": ("checkmark.circle.fill", .green)
        case "active": ("circle.inset.filled", .accentColor)
        case "failed": ("xmark.circle.fill", .red)
        default: ("circle", .secondary)
        }
        HStack(alignment: .top, spacing: 10) {
          Image(systemName: symbol)
            .foregroundStyle(color)
            .frame(width: 18)
            .padding(.top, 2)
          VStack(alignment: .leading, spacing: 2) {
            Text("\(idx + 1). \(item["title"]?.stringValue ?? "")")
              .font(.callout.weight(.medium))
            if let detail = item["detail"]?.stringValue, !detail.isEmpty {
              Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
    }
  }

  private func tableView(_ element: AgentUIElement) -> some View {
    // The card already frames it.
    let plain = inCard
    return VStack(alignment: .leading, spacing: 6) {
      if let caption = element.props["caption"]?.stringValue, !caption.isEmpty {
        Text(caption).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      }
      ViewThatFits(in: .horizontal) {
        tableGrid(element, stretches: true).padding(plain ? 0 : 10)
        ScrollView(.horizontal, showsIndicators: false) {
          tableGrid(element, stretches: false).padding(plain ? 0 : 10)
        }
      }
      .background(.primary.opacity(plain ? 0 : 0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator.opacity(plain ? 0 : 0.5)))
    }
  }

  private func tableGrid(_ element: AgentUIElement, stretches: Bool) -> some View {
    let columns = element.props["columns"]?.arrayValue ?? []
    let rows = element.props["rows"]?.arrayValue ?? []
    return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
      GridRow {
        ForEach(Array(columns.enumerated()), id: \.offset) { index, col in
          Text(col["label"]?.stringValue ?? col["key"]?.stringValue ?? "")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: stretches && index == 0 ? .infinity : nil, alignment: .leading)
            .gridColumnAlignment(columnAlignment(col["align"]?.stringValue))
        }
      }
      Divider().gridCellUnsizedAxes(.horizontal)
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        let style = row["style"]?.stringValue?.lowercased() ?? "default"
        let cells = row["cells"]?.objectValue ?? [:]
        GridRow {
          ForEach(Array(columns.enumerated()), id: \.offset) { _, col in
            let key = col["key"]?.stringValue ?? ""
            let rawCell = cells[key]
            let value = rawCell?.objectValue?["value"] ?? rawCell
            let detail = rawCell?.objectValue?["detail"]?.stringValue
            let tone = rawCell?.objectValue?["tone"]?.stringValue
            let formatted = AgentUIFormatter.format(value, format: col["format"]?.stringValue, currency: col["currency"]?.stringValue)
            VStack(alignment: horizontalAlignment(col["align"]?.stringValue), spacing: 1) {
              Text(formatted)
                .font(style == "emphasis" || style == "total" ? .callout.weight(.semibold) : .callout)
                .monospacedDigit()
                .foregroundStyle(style == "muted" ? .secondary : textToneColor(tone))
              if let detail, !detail.isEmpty {
                Text(detail).font(.caption2).foregroundStyle(.secondary)
              }
            }
          }
        }
      }
    }
  }

  private func barChartView(_ element: AgentUIElement) -> some View {
    let items = element.props["items"]?.arrayValue ?? []
    let maxVal = max(0.0001, items.compactMap { $0["value"]?.numberValue }.max() ?? 1)
    let format = element.props["format"]?.stringValue
    let currency = element.props["currency"]?.stringValue
    return VStack(alignment: .leading, spacing: 8) {
      if let title = element.props["title"]?.stringValue, !title.isEmpty {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      }
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in
        let val = max(0, item["value"]?.numberValue ?? 0)
        let color = toneColor(item["tone"]?.stringValue ?? "accent")
        let label = item["label"]?.stringValue ?? ""
        let formatted = AgentUIFormatter.format(item["value"], format: format, currency: currency)
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(label).font(.callout).lineLimit(1).truncationMode(.tail)
            Spacer()
            if let detail = item["detail"]?.stringValue, !detail.isEmpty {
              Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Text(formatted)
              .font(.callout.weight(.semibold).monospacedDigit())
          }
          Capsule().fill(color.opacity(0.14))
            .frame(height: 8)
            .overlay(alignment: .leading) {
              GeometryReader { proxy in
                Capsule().fill(color).frame(width: val > 0 ? max(8, proxy.size.width * val / maxVal) : 0)
              }
            }
            .accessibilityHidden(true)
        }
        #if os(macOS)
        .contentShape(Rectangle())
        .help("\(label) · \(formatted)")
        #endif
        .accessibilityElement(children: .combine)
      }
    }
  }

  private func progressView(_ element: AgentUIElement) -> some View {
    let value = max(0, element.props["value"]?.numberValue ?? 0)
    let total = max(0.0001, element.props["total"]?.numberValue ?? 100)
    let color = toneColor(element.props["tone"]?.stringValue ?? "accent")
    return VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(element.props["label"]?.stringValue ?? "").font(.callout.weight(.medium))
        Spacer()
        Text(element.props["detail"]?.stringValue ?? "\(Int((min(1, value / total) * 100).rounded()))%")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      ProgressView(value: min(value, total), total: total)
        .tint(color)
    }
  }

  private func codeView(_ element: AgentUIElement) -> some View {
    let code = element.props["code"]?.stringValue ?? ""
    return VStack(alignment: .leading, spacing: 5) {
      if let caption = element.props["caption"]?.stringValue, !caption.isEmpty {
        Text(caption).font(.caption).foregroundStyle(.secondary)
      }
      ScrollView(.horizontal, showsIndicators: true) {
        Text(code)
          .font(.system(.caption, design: .monospaced))
          .textSelection(.enabled)
          .padding(10)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
  }

  @ViewBuilder
  private func linkView(_ element: AgentUIElement) -> some View {
    if let raw = element.props["url"]?.stringValue, let url = URL(string: raw) {
      Link(destination: url) {
        Label(element.props["title"]?.stringValue ?? raw, systemImage: "arrow.up.right.square")
          .font(.callout)
      }
    }
  }

  @ViewBuilder
  private func imageView(_ element: AgentUIElement) -> some View {
    if let raw = element.props["url"]?.stringValue, let url = URL(string: raw) {
      let aspect: CGFloat = switch element.props["aspect"]?.stringValue?.lowercased() {
      case "square": 1
      case "portrait": 3 / 4
      default: 16 / 9
      }
      VStack(alignment: .leading, spacing: 4) {
        AsyncImage(url: url) { phase in
          switch phase {
          case .success(let image):
            image.resizable().scaledToFill()
          case .failure:
            Label("Image unavailable", systemImage: "photo")
              .foregroundStyle(.secondary)
          default:
            ProgressView()
          }
        }
        .frame(maxWidth: .infinity)
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contextMenu {
          Button {
            Task { _ = await MediaClipboard.copyImage(from: url) }
          } label: {
            Label("Copy Image", systemImage: "doc.on.doc")
          }
          Button {
            Self.copy(url)
          } label: {
            Label("Copy Image URL", systemImage: "link")
          }
        }
        if let caption = element.props["caption"]?.stringValue, !caption.isEmpty {
          Text(caption).font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }

  private static func copy(_ url: URL) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
    #else
    UIPasteboard.general.url = url
    #endif
  }

  private func galleryView(_ element: AgentUIElement) -> some View {
    let images = element.props["images"]?.arrayValue ?? []
    return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
      ForEach(Array(images.enumerated()), id: \.offset) { _, item in
        if let raw = item["url"]?.stringValue, let url = URL(string: raw) {
          VStack(alignment: .leading, spacing: 3) {
            AsyncImage(url: url) { phase in
              if case .success(let image) = phase {
                image.resizable().scaledToFill()
              } else {
                Rectangle().fill(.quaternary)
              }
            }
            .frame(height: 110)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contextMenu {
              Button {
                Task { _ = await MediaClipboard.copyImage(from: url) }
              } label: {
                Label("Copy Image", systemImage: "doc.on.doc")
              }
              Button {
                Self.copy(url)
              } label: {
                Label("Copy Image URL", systemImage: "link")
              }
            }
            if let caption = item["caption"]?.stringValue, !caption.isEmpty {
              Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
          }
        }
      }
    }
  }

  // MARK: - Controls

  private func buttonView(_ element: AgentUIElement) -> some View {
    let label = element.props["label"]?.stringValue ?? "Action"
    let role: ButtonRole? = element.props["role"]?.stringValue == "destructive" ? .destructive : nil
    let disabled = element.props["disabled"]?.boolValue ?? false
    return Button(label, role: role) {
      state.perform(element.props["action"], enclosingFormID: enclosingFormID)
    }
    .buttonStyle(.bordered)
    .disabled(disabled)
  }

  private func textFieldView(_ element: AgentUIElement) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if let label = element.props["label"]?.stringValue, !label.isEmpty {
        Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }
      TextField(
        element.props["placeholder"]?.stringValue ?? "",
        text: state.stringBinding(for: elementID, element: element)
      )
      .textFieldStyle(.roundedBorder)
      .disabled(element.props["disabled"]?.boolValue ?? false)
    }
  }

  private func textEditorView(_ element: AgentUIElement) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if let label = element.props["label"]?.stringValue, !label.isEmpty {
        Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      }
      TextEditor(text: state.stringBinding(for: elementID, element: element))
        .font(.callout)
        .frame(minHeight: 72)
        .padding(4)
        .background(.background, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        .disabled(element.props["disabled"]?.boolValue ?? false)
    }
  }

  private func toggleView(_ element: AgentUIElement) -> some View {
    Toggle(
      element.props["label"]?.stringValue ?? "",
      isOn: state.boolBinding(for: elementID, element: element)
    )
    .disabled(element.props["disabled"]?.boolValue ?? false)
  }

  private func pickerView(_ element: AgentUIElement) -> some View {
    let options = element.props["options"]?.arrayValue?.compactMap(\.stringValue) ?? []
    return Picker(
      element.props["label"]?.stringValue ?? "",
      selection: state.stringBinding(for: elementID, element: element)
    ) {
      ForEach(options, id: \.self) { option in
        Text(option).tag(option)
      }
    }
    .disabled(element.props["disabled"]?.boolValue ?? false)
  }

  private func sliderView(_ element: AgentUIElement) -> some View {
    let minVal = element.props["min"]?.numberValue ?? 0
    let maxVal = max(minVal + 1, element.props["max"]?.numberValue ?? 100)
    let step = element.props["step"]?.numberValue ?? 1
    let binding = state.numberBinding(for: elementID, element: element)
    return VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(element.props["label"]?.stringValue ?? "").font(.caption.weight(.medium)).foregroundStyle(.secondary)
        Spacer()
        Text(binding.wrappedValue.formatted(.number.precision(.fractionLength(0...1))))
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      Slider(value: binding, in: minVal...maxVal, step: step)
        .disabled(element.props["disabled"]?.boolValue ?? false)
    }
  }

  // MARK: - Helpers

  private func toneColor(_ tone: String?) -> Color {
    switch tone?.lowercased() {
    case "accent": .accentColor
    case "positive", "success": .green
    case "negative": .red
    case "warning": .orange
    case "muted": .secondary
    default: .primary
    }
  }

  private func textToneColor(_ tone: String?) -> Color {
    switch tone?.lowercased() {
    case "accent": .accentColor
    case "positive", "success": .green
    case "negative": .red
    case "warning": .orange
    case "muted": .secondary
    default: .primary
    }
  }

  private func columnAlignment(_ raw: String?) -> HorizontalAlignment {
    horizontalAlignment(raw)
  }

  private func horizontalAlignment(_ raw: String?) -> HorizontalAlignment {
    switch raw?.lowercased() {
    case "center": .center
    case "trailing": .trailing
    default: .leading
    }
  }
}
