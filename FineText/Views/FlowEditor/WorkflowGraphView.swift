import SwiftUI

/// Groups consecutive steps into jobs, leaving the fan-out visible even on a narrow canvas.
struct WorkflowGraphView<StepContent: View>: View {
  let steps: [WorkflowStepDefinition]
  let platforms: [PublishingPlatform]
  let addStep: ((PublishingPlatform?) -> Void)?
  @ViewBuilder let stepContent: (WorkflowStepDefinition) -> StepContent

  var body: some View {
    let shared = orderedSteps(for: nil)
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
          job(title: "Shared steps", icon: "square.stack", steps: prefix, platform: nil)
            .frame(width: jobWidth)
            .graphAnchor(.shared)

          if let splitIndex {
            stepContent(shared[splitIndex])
              .frame(width: splitWidth)
              .graphAnchor(.split)
              .padding(.leading, inputGap)
          }

          if !platforms.isEmpty || !tail.isEmpty {
            VStack(spacing: 20) {
              if !tail.isEmpty {
                job(title: "After split", icon: "arrow.right", steps: tail, platform: nil, canAdd: false)
                  .frame(width: jobWidth)
                  .graphAnchor(.continuation)
              }
              ForEach(platforms) { platform in
                job(
                  title: platform.displayName, icon: platform.symbolName,
                  steps: orderedSteps(for: platform), platform: platform
                )
                .frame(width: jobWidth)
                .graphAnchor(.platform(platform))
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

  private func orderedSteps(for platform: PublishingPlatform?) -> [WorkflowStepDefinition] {
    steps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
  }

  private func job(
    title: String, icon: String, steps: [WorkflowStepDefinition],
    platform: PublishingPlatform?, canAdd: Bool = true
  ) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: icon)
          .frame(width: 18)
        Text(title)
          .font(.headline)
        Text("\(steps.count)")
          .font(.caption.monospacedDigit().weight(.medium))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(.quaternary, in: Capsule())
        Spacer(minLength: 0)
        if canAdd, let addStep {
          Button { addStep(platform) } label: {
            Image(systemName: "plus")
              .frame(width: 22, height: 22)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
          .help(platform.map { "Add step to \($0.displayName)" } ?? "Add shared step")
          .accessibilityLabel("Add step to \(title)")
        }
      }
      .padding(.leading, 14)
      .padding(.trailing, 8)
      .frame(height: 38)
      .background(.secondary.opacity(0.07))
      .contextMenu {
        if canAdd, let addStep {
          Button("Add Step…", systemImage: "plus") { addStep(platform) }
        }
      }

      Divider()
      VStack(spacing: 2) {
        ForEach(steps) { step in
          stepContent(step)
        }
        if steps.isEmpty {
          if canAdd, let addStep {
            Button("Add Step…", systemImage: "plus") { addStep(platform) }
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
  case shared, split, continuation, platform(PublishingPlatform)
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
