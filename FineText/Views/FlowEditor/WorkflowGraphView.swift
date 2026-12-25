import SwiftUI

/// Display metadata shared by the saved graph and editor.
struct GraphStep {
  let definition: WorkflowStepDefinition
  let number: Int?
  let skippedInput: StepKind?
}

/// Group consecutive steps into jobs, with parallel outputs arranged in rows.
struct WorkflowGraphView<StepContent: View>: View {
  let steps: [WorkflowStepDefinition]
  typealias Branch = WorkflowGraphBuilder.Branch
  let branches: [Branch]
  /// Draws this step's input and consumers in the accent color.
  var selectedStepID: UUID? = nil
  let addStep: ((Branch?) -> Void)?
  var editDestination: ((Branch) -> Void)? = nil
  var editContent: ((PostPlan) -> Void)? = nil
  var addPost: ((Branch) -> Void)? = nil
  var addPlatform: (() -> Void)? = nil
  var deleteBranch: ((Branch) -> Void)? = nil
  @ViewBuilder let stepContent: (GraphStep) -> StepContent

  var body: some View {
    let shared = steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    let splitIndex = shared.firstIndex { $0.kind == .splitByPlatform }
    let prefix = Array(shared.prefix(splitIndex ?? shared.count))
    // Older versions can have more shared steps following the split. These depend
    // on the split in parallel with platform jobs, not upstream of them.
    let tail = splitIndex.map { Array(shared.dropFirst($0 + 1)) } ?? []

    let links = GraphLinks(steps: steps)
    let nodes = cards(prefix: prefix, split: splitIndex.map { shared[$0] }, tail: tail)
    // A nil output represents the legacy "After split" card.
    let outputs: [Branch?] = (tail.isEmpty ? [] : [nil]) + branches
    let parallel = outputs.count > 1
    // Give long jobs room for subtitles. Short jobs can fit three abreast beside the inspector.
    let cardMinimum: CGFloat = branches.contains { $0.steps.count > 4 } ? 240 : 192

    GeometryReader { viewport in
      let compact = viewport.size.width < 750
      let inset: CGFloat = compact ? 14 : 20
      let splitWidth: CGFloat = compact ? 142 : 178
      let inputGap: CGFloat = compact ? 26 : 34
      let outputGap: CGFloat = compact ? 44 : 60
      let available = viewport.size.width - 2 * inset
      let minimumWidth: CGFloat = addStep == nil ? 168 : 198
      let inlineWidth = (available - outputGap - (splitIndex == nil ? 0 : splitWidth + inputGap)) / 2
      let gap: CGFloat = 24
      let gutter: CGFloat = CGFloat(outputs.count) * (cardMinimum + gap) > available + gap && outputs.count > 2 ? 16 : 0
      let rowWidth = available - 2 * gutter
      let capacity = Int((rowWidth + gap) / (cardMinimum + gap))
      let columns = parallel ? min(outputs.count, max(2, capacity)) : 1
      let columnWidth = (rowWidth + gap) / CGFloat(columns) - gap
      let jobWidth = min(308, parallel ? max(cardMinimum, columnWidth) : max(minimumWidth, inlineWidth))
      let layout = parallel ? AnyLayout(VStackLayout(spacing: 44)) : AnyLayout(HStackLayout(spacing: outputGap))

      ScrollView([.horizontal, .vertical]) {
        layout {
          HStack(spacing: inputGap) {
            job(title: "Shared steps", icon: "square.stack", steps: prefix, branch: nil, node: .shared, links: links)
              .frame(width: parallel ? 308 : jobWidth)
              .graphAnchor(.shared)

            if let splitIndex {
              stepContent(links.row(shared[splitIndex], number: nil))
                .frame(width: splitWidth)
                .graphAnchor(.split)
            }
          }

          if !outputs.isEmpty {
            VStack(alignment: .leading, spacing: 44) {
              ForEach(Array(stride(from: 0, to: outputs.count, by: columns)), id: \.self) { start in
                HStack(alignment: .top, spacing: gap) {
                  ForEach(start..<min(start + columns, outputs.count), id: \.self) { index in
                    let branch = outputs[index]
                    let node = branch.map { GraphNode.branch($0.id) } ?? .continuation
                    job(title: branch?.title ?? "After split", icon: branch?.symbol ?? "arrow.right",
                        steps: branch?.steps ?? tail, branch: branch, node: node, links: links, canAdd: branch != nil)
                      .frame(width: jobWidth)
                      .graphAnchor(node)
                  }
                }
              }
            }
          }
        }
        .padding(.horizontal, gutter)
        .backgroundPreferenceValue(GraphAnchors.self) { anchors in
          GeometryReader { geometry in
            GraphConnections(nodes: nodes, inputs: links.inputs, parallel: parallel, selectedID: selectedStepID,
                             frames: anchors.mapValues { geometry[$0] }).equatable()
          }
        }
        .padding(inset)
        .frame(minWidth: viewport.size.width, minHeight: viewport.size.height)
        .contentShape(Rectangle())
        .contextMenu {
          if let addStep {
            Menu("Add Step", systemImage: "plus") {
              Button("Shared Steps…", systemImage: "square.stack") { addStep(nil) }
              ForEach(branches) { branch in
                Button("\(branch.title)…", systemImage: branch.symbol) { addStep(branch) }
              }
            }
          }
          if let addPlatform {
            Button("Add Platform…", systemImage: "arrow.triangle.branch", action: addPlatform)
          }
        }
      }
      .background {
        Canvas { context, size in
          var dots = Path()
          for x in stride(from: 10.0, to: size.width, by: 20) {
            for y in stride(from: 10.0, to: size.height, by: 20) {
              dots.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
            }
          }
          context.fill(dots, with: .color(.secondary.opacity(0.22)))
        }
        .background(Color(nsColor: .windowBackgroundColor))
      }
    }
  }

  private func cards(prefix: [WorkflowStepDefinition], split: WorkflowStepDefinition?,
                     tail: [WorkflowStepDefinition]) -> [UUID: GraphNode] {
    var nodes: [UUID: GraphNode] = [:]
    for step in prefix { nodes[step.id] = .shared }
    if let split { nodes[split.id] = .split }
    for step in tail { nodes[step.id] = .continuation }
    for branch in branches {
      for step in branch.steps { nodes[step.id] = .branch(branch.id) }
    }
    return nodes
  }

  @ViewBuilder
  private func branchActions(_ branch: Branch) -> some View {
    Button("Add Step…", systemImage: "plus") { addStep?(branch) }
    if !branch.isPrefix, let editDestination {
      Button("Edit Destination…", systemImage: "pencil") { editDestination(branch) }
    }
    if !branch.isPrefix, let editContent {
      PostContentButtons(plans: WorkflowGraphBuilder.postPlans(for: branch, in: steps), edit: editContent)
      if let addPost { Button("Add Compose Post…", systemImage: "paperplane") { addPost(branch) } }
    }
  }

  private func job(
    title: String, icon: String, steps: [WorkflowStepDefinition],
    branch: Branch?, node: GraphNode, links: GraphLinks, canAdd: Bool = true
  ) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: icon)
          .frame(width: 18)
        Text(title)
          .font(.headline)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
          .help(title)
        Text("\(steps.count)")
          .font(.caption.monospacedDigit().weight(.medium))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(.quaternary, in: Capsule())
        Spacer(minLength: 0)
        if canAdd, let addStep {
          if let branch {
            Menu {
              branchActions(branch)
            } label: {
              Image(systemName: "plus").frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Actions for \(title)")
            .accessibilityLabel("Actions for \(title)")
          } else {
            Button { addStep(nil) } label: {
              Image(systemName: "plus").frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Add shared step")
            .accessibilityLabel("Add shared step")
          }
        }
      }
      .padding(.leading, 14)
      .padding(.trailing, 8)
      .padding(.vertical, 6)
      .frame(minHeight: 38)
      .background(.secondary.opacity(0.07))
      .graphAnchor(.header(node))
      .contextMenu {
        if canAdd, let addStep {
          if let branch {
            branchActions(branch)
          } else {
            Button("Add Step…", systemImage: "plus") { addStep(nil) }
          }
          if let addPlatform {
            Button("Add Platform…", systemImage: "arrow.triangle.branch", action: addPlatform)
          }
          if let branch, !branch.isPrefix, let deleteBranch {
            Divider()
            Button("Delete \(branch.title)…", systemImage: "trash", role: .destructive) {
              deleteBranch(branch)
            }
          }
        }
      }

      Divider()
      // Leave room between numbers for arrows, and beside them for the side track.
      VStack(spacing: 8) {
        ForEach(steps.enumerated(), id: \.element.id) { index, step in
          stepContent(links.row(step, number: index + 1))
        }
        if steps.isEmpty {
          if canAdd, let addStep {
            Button("Add Step…", systemImage: "plus") { addStep(branch) }
              .buttonStyle(.borderless)
              .frame(height: 34)
          } else {
            Text("No steps")
              .font(.callout)
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, minHeight: 34)
          }
        }
      }
      .padding(6)
      .padding(.top, 4)
      .padding(.leading, 8)

      if let editContent, let branch {
        let plans = WorkflowGraphBuilder.postPlans(for: branch, in: self.steps)
        if plans.isEmpty, !branch.isPrefix, let addPost {
          Divider()
          MissingPostSummary(title: branch.title) { addPost(branch) }
            .background(.secondary.opacity(0.05))
        }
        ForEach(plans) { plan in
          Divider()
          PostContentSummary(plan: plan, selectedStepID: selectedStepID) { editContent(plan) }
            .background(.secondary.opacity(0.05))
        }
      }
    }
    .overlayPreferenceValue(GraphAnchors.self) { anchors in
      GeometryReader { geometry in
        StepConnections(ids: steps.map(\.id), node: node, inputs: links.inputs, selectedID: selectedStepID,
                        frames: anchors.mapValues { geometry[$0] }).equatable()
      }
    }
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.32)))
    .shadow(color: .black.opacity(0.06), radius: 3, y: 2)
  }
}

/// Resolve dependency and display order once, including steps that start from the split or draft.
private struct GraphLinks {
  let inputs: [UUID: UUID]
  let skippedInputs: [UUID: StepKind]

  init(steps: [WorkflowStepDefinition]) {
    let inputs = Dictionary(WorkflowGraphBuilder.deriveEdges(from: steps).map { ($0.toStepID, $0.fromStepID) },
                            uniquingKeysWith: { first, _ in first })
    self.inputs = inputs
    var skipped: [UUID: StepKind] = [:]
    if steps.contains(where: { !$0.usesPreviousOutput }) {
      let kinds = Dictionary(steps.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
      for edge in WorkflowGraphBuilder.deriveEdges(from: steps, orderOnly: true) {
        if let input = inputs[edge.toStepID], input != edge.fromStepID {
          skipped[edge.toStepID] = kinds[input]
        }
      }
    }
    skippedInputs = skipped
  }

  func row(_ step: WorkflowStepDefinition, number: Int?) -> GraphStep {
    GraphStep(definition: step, number: number, skippedInput: step.usesPreviousOutput ? nil : skippedInputs[step.id])
  }
}

private indirect enum GraphNode: Hashable, Sendable {
  case shared, split, continuation, branch(WorkflowGraphBuilder.Branch.ID)
  case step(UUID), header(GraphNode)
}

private struct GraphAnchors: PreferenceKey {
  static let defaultValue: [GraphNode: Anchor<CGRect>] = [:]

  static func reduce(value: inout [GraphNode: Anchor<CGRect>], nextValue: () -> [GraphNode: Anchor<CGRect>]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

private extension View {
  /// Adds to the anchors of nested views, so a card keeps the ones from its steps.
  func graphAnchor(_ node: GraphNode) -> some View {
    transformAnchorPreference(key: GraphAnchors.self, value: .bounds) { $0[node] = $1 }
  }
}

/// A step's position in its card. Dependency lines attach here.
struct StepNumber: View {
  let step: WorkflowStepDefinition
  let number: Int

  var body: some View {
    Text("\(number)")
      .font(.caption.monospacedDigit().weight(.semibold))
      .foregroundStyle(.secondary)
      .frame(width: 20, height: 22)
      .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
      .graphAnchor(.step(step.id))
  }
}

/// Lines and arrowheads, with the selected step's own connections drawn on top.
private struct GraphLines {
  private var paths: [Bool: (lines: Path, heads: Path)] = [:]

  mutating func add(_ points: [CGPoint], highlighted: Bool, port: Bool = false) {
    guard let start = points.first, let end = points.last, points.count > 1 else { return }
    var (lines, heads) = paths[highlighted] ?? (Path(), Path())
    lines.move(to: start)
    for index in points.indices.dropFirst().dropLast() {
      let (before, turn, after) = (points[index - 1], points[index], points[index + 1])
      let radius = min(10, hypot(turn.x - before.x, turn.y - before.y) / 2, hypot(after.x - turn.x, after.y - turn.y) / 2)
      if radius > 0.5 { lines.addArc(tangent1End: turn, tangent2End: after, radius: radius) }
      else { lines.addLine(to: turn) }
    }
    let from = points[points.count - 2]
    let down = abs(end.y - from.y) > abs(end.x - from.x)
    // Stop at the base of the arrowhead. Overlapping translucent strokes look darker.
    lines.addLine(to: down ? CGPoint(x: end.x, y: end.y - 6) : CGPoint(x: end.x - 6, y: end.y))
    heads.move(to: end)
    heads.addLine(to: down ? CGPoint(x: end.x - 4, y: end.y - 6) : CGPoint(x: end.x - 6, y: end.y - 4))
    heads.addLine(to: down ? CGPoint(x: end.x + 4, y: end.y - 6) : CGPoint(x: end.x - 6, y: end.y + 4))
    heads.closeSubpath()
    if port { heads.addEllipse(in: CGRect(x: start.x - 3, y: start.y - 3, width: 6, height: 6)) }
    paths[highlighted] = (lines, heads)
  }

  func draw(in context: GraphicsContext) {
    for highlighted in [false, true] {
      guard let (lines, heads) = paths[highlighted] else { continue }
      let color = highlighted ? Color.accentColor : .secondary.opacity(0.7)
      context.stroke(lines, with: .color(color), lineWidth: highlighted ? 2 : 1.5)
      context.fill(heads, with: .color(color))
    }
  }
}

/// Links steps inside a card. A step that skips the previous one is fed by the side track.
private struct StepConnections: View, Equatable {
  let ids: [UUID]
  let node: GraphNode
  let inputs: [UUID: UUID]
  let selectedID: UUID?
  let frames: [GraphNode: CGRect]

  var body: some View {
    Canvas { context, _ in
      var drawing = GraphLines()
      let track: CGFloat = 8
      let top = (frames[.header(node)]?.maxY ?? 0) + 1
      for (index, id) in ids.enumerated() {
        guard let frame = frames[.step(id)],
              let source = inputs[id] else { continue }
        let highlighted = selectedID == id || selectedID == source
        let input = frames[.step(source)]
        if index == 0 {
          drawing.add([CGPoint(x: frame.midX, y: top), CGPoint(x: frame.midX, y: frame.minY - 1)], highlighted: highlighted)
        } else if let input, ids[index - 1] == source {
          drawing.add([CGPoint(x: frame.midX, y: input.maxY + 1), CGPoint(x: frame.midX, y: frame.minY - 1)],
                      highlighted: highlighted)
        } else {
          let start = input.map { [CGPoint(x: $0.minX - 1, y: $0.midY), CGPoint(x: track, y: $0.midY)] }
            ?? [CGPoint(x: track, y: top)]
          drawing.add(start + [CGPoint(x: track, y: frame.midY), CGPoint(x: frame.minX - 1, y: frame.midY)],
                      highlighted: highlighted)
        }
      }
      drawing.draw(in: context)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// Links cards. Measured after layout so connectors follow edits and wrapped titles.
private struct GraphConnections: View, Equatable {
  /// The card that holds each step.
  let nodes: [UUID: GraphNode]
  let inputs: [UUID: UUID]
  let parallel: Bool
  let selectedID: UUID?
  let frames: [GraphNode: CGRect]

  var body: some View {
    Canvas { context, _ in
      var drawing = GraphLines()
      var reached = Set<GraphNode>()
      for (destination, input) in inputs {
        guard let from = nodes[input], let to = nodes[destination], from != to,
              let source = frames[from], let target = frames[to] else { continue }
        let highlighted = selectedID == input || selectedID == destination
        reached.insert(to)
        connect(source, exitY: frames[.step(input)]?.midY ?? source.midY, to: target, node: to,
                highlighted: highlighted, in: &drawing)
      }
      // Empty cards have no step to link yet, but still belong to the flow.
      if let shared = frames[.shared] {
        for (node, frame) in frames where !reached.contains(node) {
          switch node {
          case .split: connect(shared, exitY: shared.midY, to: frame, node: node, highlighted: false, in: &drawing)
          case .branch, .continuation:
            let source = frames[.split] ?? shared
            connect(source, exitY: source.midY, to: frame, node: node, highlighted: false, in: &drawing)
          case .shared, .step, .header: break
          }
        }
      }
      drawing.draw(in: context)
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func connect(_ source: CGRect, exitY: CGFloat, to target: CGRect, node: GraphNode,
                       highlighted: Bool, in drawing: inout GraphLines) {
    if parallel, node != .split, let shared = frames[.shared] {
      // Run the split through the space above each row, using the left gutter to reach later rows.
      let rail = target.minY - 22
      let end = CGPoint(x: target.midX, y: target.minY - 1)
      let firstRail = shared.maxY + 22
      var path: [CGPoint]
      let entryY: CGFloat
      if source.minY > shared.maxY {
        // A platform-specific preparation card feeds sibling posts from its right edge.
        let side = source.maxX + 12
        let y = source.minY - 12
        path = [CGPoint(x: source.maxX, y: exitY), CGPoint(x: side, y: exitY), CGPoint(x: side, y: y)]
        if target.minY > source.maxY {
          path += [CGPoint(x: 8, y: y), CGPoint(x: 8, y: rail)]
          entryY = rail
        } else {
          entryY = y
        }
      } else {
        entryY = rail
        path = [CGPoint(x: source.midX, y: source.maxY), CGPoint(x: source.midX, y: firstRail)]
        if rail > firstRail + 1 {
          path += [CGPoint(x: 8, y: firstRail), CGPoint(x: 8, y: rail)]
        }
      }
      path += [CGPoint(x: end.x, y: entryY), end]
      drawing.add(path, highlighted: highlighted, port: true)
      return
    }
    let end = CGPoint(x: target.minX - 1, y: frames[.header(node)]?.midY ?? target.midY)
    let start = CGPoint(x: source.maxX, y: exitY)
    let turn = (start.x + end.x) / 2
    drawing.add(abs(start.y - end.y) < 1 ? [start, end] :
                  [start, CGPoint(x: turn, y: start.y), CGPoint(x: turn, y: end.y), end],
                highlighted: highlighted, port: true)
  }
}
