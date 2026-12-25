import SwiftUI

/// The component grid. While customizing, cards are dragged to a new place and resized from their corner.
struct InsightBoard: View {
  let store: InsightDashboardStore
  let data: InsightDataset
  let customizing: Bool
  let onOpen: (InsightWidget) -> Void
  let onAskAgent: (InsightWidget) -> Void

  /// The card being moved or resized. Positions are in the grid's coordinates.
  private struct Held {
    let widget: InsightWidget
    let frame: CGRect
    let grab: CGSize
    let before: [InsightWidget]
    let resizing: Bool
    var pointer: CGPoint

    var floating: CGRect {
      guard resizing else { return CGRect(origin: CGPoint(x: pointer.x - grab.width, y: pointer.y - grab.height), size: frame.size) }
      return CGRect(origin: frame.origin, size: CGSize(width: max(90, frame.width + pointer.x - frame.minX - grab.width),
                                                       height: max(80, frame.height + pointer.y - frame.minY - grab.height)))
    }
  }

  private struct Scroll: Equatable {
    var offset: CGFloat = 0
    var height: CGFloat = 0
    var limit: CGFloat = 0
  }

  private static let space = "insights.board"
  private static let padding: CGFloat = 18
  @State private var width: CGFloat = 0
  @State private var held: Held?
  @State private var scroll = Scroll()
  @State private var position = ScrollPosition(edge: .top)
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Scrolls while a card is held near the top or bottom.
  private var direction: CGFloat {
    guard let held, !held.resizing else { return 0 }
    let y = held.pointer.y + Self.padding - scroll.offset
    if y < 48 && scroll.offset > 0 { return -1 }
    if y > scroll.height - 48 && scroll.offset < scroll.limit { return 1 }
    return 0
  }

  var body: some View {
    let grid = InsightGrid(width: width)
    let widgets = store.widgets
    let frames = grid.frames(widgets)
    ScrollView {
      ZStack(alignment: .topLeading) {
        Color.clear
        if width > 0 {
          if let held, let index = widgets.firstIndex(where: { $0.id == held.widget.id }) {
            InsightCard.shape.fill(Color.accentColor.opacity(0.08))
              .overlay(InsightCard.shape.strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
              .frame(width: frames[index].width, height: frames[index].height)
              .offset(x: frames[index].minX, y: frames[index].minY)
              .accessibilityHidden(true)
          }
          ForEach(Array(zip(widgets, frames)), id: \.0.id) { widget, slot in
            let isHeld = held?.widget.id == widget.id
            tile(widget, frame: isHeld ? held!.floating : slot, isHeld: isHeld, grid: grid)
          }
        }
      }
      .frame(height: max(1, frames.map(\.maxY).max() ?? 0), alignment: .topLeading)
      .coordinateSpace(.named(Self.space))
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
      .padding(Self.padding)
    }
    .scrollPosition($position)
    .onScrollGeometryChange(for: Scroll.self) {
      let height = $0.containerSize.height - $0.contentInsets.top - $0.contentInsets.bottom
      return Scroll(offset: $0.contentOffset.y + $0.contentInsets.top, height: height, limit: max(0, $0.contentSize.height - height))
    } action: { old, new in
      scroll = new
      guard held != nil, old.offset != new.offset else { return }
      // The pointer stays still while the page moves under it.
      held?.pointer.y += new.offset - old.offset
      arrange()
    }
    .task(id: direction) {
      let direction = direction
      while direction != 0, !Task.isCancelled {
        position.scrollTo(y: min(scroll.limit, max(0, scroll.offset + direction * 9)))
        try? await Task.sleep(for: .milliseconds(16))
      }
    }
    .onChange(of: widgets.map(\.id)) { old, new in
      guard held == nil, new.count > old.count, let index = new.lastIndex(where: { !old.contains($0) }) else { return }
      let frame = InsightGrid(width: width).frames(store.widgets)[index]
      withAnimation(reduceMotion ? nil : .snappy) { position.scrollTo(y: max(0, frame.minY - 40)) }
    }
    .onChange(of: customizing) { if !customizing { release() } }
    .accessibilityIdentifier("insights.dashboard")
  }

  private func tile(_ widget: InsightWidget, frame: CGRect, isHeld: Bool, grid: InsightGrid) -> some View {
    InsightTile(widget: widget, data: data, scope: store.scope, customizing: customizing, isHeld: isHeld, space: Self.space,
                onOpen: { onOpen(widget) }, onRemove: { remove(widget) }, onDrag: { drag(widget, $0, resizing: $1) }, onRelease: release)
      .contextMenu { if held == nil { menu(widget) } }
      .frame(width: frame.width, height: frame.height)
      .scaleEffect(isHeld && held?.resizing == false && !reduceMotion ? 1.02 : 1)
      .shadow(color: .black.opacity(isHeld ? 0.22 : 0), radius: isHeld ? 14 : 0, y: isHeld ? 6 : 0)
      .offset(x: frame.minX, y: frame.minY)
      .zIndex(isHeld ? 1 : 0)
      .animation(isHeld || reduceMotion ? nil : .snappy(duration: 0.28), value: frame)
  }

  // MARK: Dragging

  private func drag(_ widget: InsightWidget, _ value: DragGesture.Value, resizing: Bool) {
    if held == nil {
      guard let index = store.widgets.firstIndex(where: { $0.id == widget.id }) else { return }
      let frame = InsightGrid(width: width).frames(store.widgets)[index]
      let grab = CGSize(width: value.startLocation.x - frame.minX, height: value.startLocation.y - frame.minY)
      held = Held(widget: widget, frame: frame, grab: grab, before: store.widgets, resizing: resizing, pointer: value.location)
      Haptics.tap()
    }
    guard held?.widget.id == widget.id else { return }
    held?.pointer = value.location
    arrange()
  }

  private func arrange() {
    guard let held else { return }
    let grid = InsightGrid(width: width), before = store.widgets
    if held.resizing {
      store.previewSize(held.widget.id, grid.span(for: held.floating.size, from: held.widget))
    } else {
      store.preview(grid.order(store.widgets, moving: held.widget.id, to: held.floating.origin))
    }
    if store.widgets != before { Haptics.tap() }
  }

  private func release() {
    guard let held else { return }
    self.held = nil
    store.finish(from: held.before)
    Haptics.success()
  }

  private func remove(_ widget: InsightWidget) {
    withAnimation(reduceMotion ? nil : .snappy) { store.remove(widget.id) }
    Haptics.tap()
  }

  // MARK: Menu

  /// Everything dragging does, for keyboard and assistive use.
  @ViewBuilder private func menu(_ widget: InsightWidget) -> some View {
    let index = store.widgets.firstIndex { $0.id == widget.id } ?? 0
    Button("Show Details", systemImage: "arrow.up.left.and.arrow.down.right") { onOpen(widget) }
    Button("Change with Agent…", systemImage: "sparkles") { onAskAgent(widget) }
    Divider()
    Picker("Width", systemImage: "arrow.left.and.right", selection: Binding(get: { widget.width }, set: { store.resize(widget.id, width: $0) })) {
      ForEach(1...InsightGrid.columns, id: \.self) { Text("\($0) column\($0 == 1 ? "" : "s")").tag($0) }
    }.pickerStyle(.menu)
    Picker("Height", systemImage: "arrow.up.and.down", selection: Binding(get: { widget.height }, set: { store.resize(widget.id, height: $0) })) {
      ForEach(1...InsightGrid.maxHeight, id: \.self) { Text("\($0) row\($0 == 1 ? "" : "s")").tag($0) }
    }.pickerStyle(.menu)
    Button("Move Earlier", systemImage: "arrow.left") { store.move(widget.id, by: -1) }.disabled(index == 0)
    Button("Move Later", systemImage: "arrow.right") { store.move(widget.id, by: 1) }.disabled(index == store.widgets.count - 1)
    Divider()
    Button("Remove from Dashboard", systemImage: "minus.circle", role: .destructive) { remove(widget) }
  }
}

private struct InsightTile: View {
  let widget: InsightWidget
  let data: InsightDataset
  let scope: InsightScope
  let customizing: Bool
  let isHeld: Bool
  let space: String
  let onOpen: () -> Void
  let onRemove: () -> Void
  let onDrag: (DragGesture.Value, _ resizing: Bool) -> Void
  let onRelease: () -> Void
  /// Resets even when the system cancels the gesture, so a card is never left in the air.
  @GestureState private var dragging = false
  /// The remove button, and the move handle on touch, less the card's own padding.
  #if os(macOS)
  private static let controlsWidth: CGFloat = 24
  #else
  private static let controlsWidth: CGFloat = 66
  #endif

  private func gesture(resizing: Bool) -> some Gesture {
    DragGesture(minimumDistance: 3, coordinateSpace: .named(space))
      .updating($dragging) { _, state, _ in state = true }
      .onChanged { onDrag($0, resizing) }
      .onEnded { _ in onRelease() }
  }

  var body: some View {
    InsightCard(component: widget.component, data: data, scope: scope, onOpen: customizing ? nil : onOpen,
                controlsWidth: customizing ? Self.controlsWidth : 0)
      .allowsHitTesting(!customizing)
      .overlay {
        if customizing { editor }
      }
      .onChange(of: dragging) { if !dragging { onRelease() } }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(widget.component.title)
      .accessibilityIdentifier("insights.widget.\(widget.component.id)")
  }

  private var editor: some View {
    ZStack {
      InsightCard.shape.strokeBorder(Color.accentColor.opacity(isHeld ? 0.9 : 0.45), lineWidth: 1.5)
        #if os(macOS)
        .contentShape(InsightCard.shape)
        .gesture(gesture(resizing: false))
        .pointerStyle(isHeld ? .grabActive : .grabIdle)
        #endif
      VStack {
        HStack(spacing: 0) {
          Spacer()
          #if os(iOS)
          // A handle, so the rest of the card still scrolls the page.
          Image(systemName: "line.3.horizontal").font(.body.weight(.semibold)).foregroundStyle(.secondary)
            .frame(width: 44, height: 40).contentShape(.rect)
            .highPriorityGesture(gesture(resizing: false))
            .accessibilityLabel("Move \(widget.component.title)")
            .accessibilityIdentifier("insights.move.\(widget.component.id)")
          #endif
          Button(action: onRemove) {
            Image(systemName: "minus.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white, .red)
              .padding(6).contentShape(.rect)
          }
          .buttonStyle(.plain)
          .help("Remove")
          .accessibilityLabel("Remove \(widget.component.title)")
          .accessibilityIdentifier("insights.remove.\(widget.component.id)")
        }
        Spacer()
        HStack {
          Spacer()
          Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption.weight(.bold)).foregroundStyle(.white)
            .frame(width: 24, height: 24).background(Color.accentColor, in: Circle())
            .padding(6).contentShape(.rect)
            .highPriorityGesture(gesture(resizing: true))
            #if os(macOS)
            .pointerStyle(.frameResize(position: .bottomTrailing))
            #endif
            .help("Drag to resize")
            .accessibilityLabel("Resize \(widget.component.title)")
            .accessibilityValue("\(widget.width) by \(widget.height)")
            .accessibilityIdentifier("insights.resize.\(widget.component.id)")
        }
      }
    }
  }
}
