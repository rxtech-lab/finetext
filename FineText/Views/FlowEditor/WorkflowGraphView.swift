import SwiftUI

/// Groups consecutive steps into jobs, leaving the fan-out visible even on a narrow canvas.
struct WorkflowGraphView<StepContent: View>: View {
  let steps: [WorkflowStepDefinition]
  typealias Branch = WorkflowGraphBuilder.Branch
  let branches: [Branch]
  let addStep: ((Branch?) -> Void)?
  var setAlias: ((Branch) -> Void)? = nil
  var editDestination: ((WorkflowStepDefinition) -> Void)? = nil
  var addPlatform: (() -> Void)? = nil
  var deleteBranch: ((Branch) -> Void)? = nil
  @ViewBuilder let stepContent: (WorkflowStepDefinition) -> StepContent

  var body: some View {
    let shared = steps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }
    let splitIndex = shared.firstIndex { $0.kind == .splitByPlatform }
    let prefix = Array(shared.prefix(splitIndex ?? shared.count))
    // Older versions can have more shared steps following the split. These depend
    // on the split in parallel with platform jobs, not upstream of them.
    let tail = splitIndex.map { Array(shared.dropFirst($0 + 1)) } ?? []

    GeometryReader { viewport in
      let compact = viewport.size.width < 750
      let inset: CGFloat = compact ? 14 : 20
      let splitWidth: CGFloat = compact ? 142 : 178
      let inputGap: CGFloat = compact ? 26 : 34
      let outputGap: CGFloat = compact ? 44 : 60
      let available = viewport.size.width - 2 * inset - outputGap
      let minimumWidth: CGFloat = addStep == nil ? 168 : 198
      let jobWidth = min(308, max(minimumWidth, (available - (splitIndex == nil ? 0 : splitWidth + inputGap)) / 2))
      ScrollView([.horizontal, .vertical]) {
        HStack(spacing: 0) {
          job(title: "Shared steps", icon: "square.stack", steps: prefix, branch: nil)
            .frame(width: jobWidth)
            .graphAnchor(.shared)

          if let splitIndex {
            stepContent(shared[splitIndex])
              .frame(width: splitWidth)
              .graphAnchor(.split)
              .padding(.leading, inputGap)
          }

          if !branches.isEmpty || !tail.isEmpty {
            VStack(spacing: 20) {
              if !tail.isEmpty {
                job(title: "After split", icon: "arrow.right", steps: tail, branch: nil, canAdd: false)
                  .frame(width: jobWidth)
                  .graphAnchor(.continuation)
              }
              ForEach(branches) { branch in
                job(
                  title: branch.title, icon: branch.platform.symbolName,
                  steps: branch.steps, branch: branch
                )
                .frame(width: jobWidth)
                .graphAnchor(.branch(branch.id))
              }
            }
            .padding(.leading, outputGap)
          }
        }
        .backgroundPreferenceValue(GraphAnchors.self) { anchors in
          GeometryReader { geometry in
            GraphConnections(frames: anchors.mapValues { geometry[$0] })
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
                Button("\(branch.title)…", systemImage: branch.platform.symbolName) { addStep(branch) }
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

  @ViewBuilder
  private func branchActions(_ branch: Branch) -> some View {
    Button("Add Step…", systemImage: "plus") { addStep?(branch) }
    if !branch.isPrefix, let setAlias {
      Button(branch.alias == nil ? "Add Alias…" : "Edit Alias…", systemImage: "tag") { setAlias(branch) }
    }
    if let rewrite = branch.rewrite, let editDestination {
      Button("Edit Destination…", systemImage: "pencil") { editDestination(rewrite) }
    }
  }

  private func job(
    title: String, icon: String, steps: [WorkflowStepDefinition],
    branch: Branch?, canAdd: Bool = true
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
      VStack(spacing: 2) {
        ForEach(steps) { step in
          stepContent(step)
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
    }
    .background(Color(nsColor: .controlBackgroundColor))
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.32)))
    .shadow(color: .black.opacity(0.06), radius: 3, y: 2)
  }
}

private enum GraphNode: Hashable {
  case shared, split, continuation, branch(WorkflowGraphBuilder.Branch.ID)
}

private struct GraphAnchors: PreferenceKey {
  static let defaultValue: [GraphNode: Anchor<CGRect>] = [:]

  static func reduce(value: inout [GraphNode: Anchor<CGRect>], nextValue: () -> [GraphNode: Anchor<CGRect>]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

private extension View {
  func graphAnchor(_ node: GraphNode) -> some View {
    anchorPreference(key: GraphAnchors.self, value: .bounds) { [node: $0] }
  }
}

/// Measure the cards after layout so connectors follow edits and wrapped titles.
private struct GraphConnections: View {
  let frames: [GraphNode: CGRect]

  var body: some View {
    Canvas { context, _ in
      guard let shared = frames[.shared] else { return }
      var lines = Path()
      var ports = Path()
      for (node, frame) in frames where node != .shared {
        // Route sibling posts from their common platform card when present.
        if case .branch(let id) = node, id.rewriteID != nil,
           let prefix = frames[.branch(.init(platform: id.platform, rewriteID: nil))] {
          let start = CGPoint(x: prefix.minX, y: prefix.midY)
          let end = CGPoint(x: frame.minX, y: frame.midY)
          lines.move(to: start)
          lines.addLine(to: CGPoint(x: start.x - 14, y: start.y))
          lines.addLine(to: CGPoint(x: start.x - 14, y: end.y))
          lines.addLine(to: end)
          ports.addEllipse(in: CGRect(x: end.x - 3, y: end.y - 3, width: 6, height: 6))
          continue
        }
        let source = node == .split ? shared : frames[.split] ?? shared
        let start = CGPoint(x: source.maxX, y: source.midY)
        let end = CGPoint(x: frame.minX, y: frame.midY)
        let midX = (start.x + end.x) / 2
        let radius = min(12, abs(end.y - start.y) / 2)
        lines.move(to: start)
        if radius > 0 {
          let turn = CGPoint(x: midX, y: end.y)
          lines.addArc(tangent1End: CGPoint(x: midX, y: start.y), tangent2End: turn, radius: radius)
          lines.addArc(tangent1End: turn, tangent2End: end, radius: radius)
        }
        lines.addLine(to: end)
        for point in [start, end] {
          ports.addEllipse(in: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
        }
      }
      context.stroke(lines, with: .color(.secondary.opacity(0.65)), lineWidth: 1.6)
      context.fill(ports, with: .color(.secondary))
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
