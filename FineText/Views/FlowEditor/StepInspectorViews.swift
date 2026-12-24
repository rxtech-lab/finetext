import SwiftUI

enum StepInspectorTab: String, CaseIterable, Identifiable {
  case setup = "Setup"
  case result = "Result"
  var id: Self { self }
}

extension StepExecutionState {
  var tint: Color {
    switch self {
    case .completed: .green
    case .running: .blue
    case .needsReview, .interrupted, .needsVerification, .outdated: .orange
    case .failed: .red
    case .waiting, .skipped: .secondary
    }
  }

  /// The step can't move on until someone looks at its result.
  var needsAttention: Bool {
    [.needsReview, .interrupted, .needsVerification, .failed].contains(self)
  }
}

struct StepInspectorHeader: View {
  let step: WorkflowStepDefinition
  let location: String
  let state: StepExecutionState?
  @Binding var tab: StepInspectorTab
  let editStep: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .top, spacing: 12) {
        Image(systemName: step.kind.symbolName)
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 38, height: 38)
          .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 10))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(step.displayLabel)
            .font(.title3.weight(.semibold))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
          Text(location)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
        Button("Edit Step…", systemImage: "pencil", action: editStep)
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .help("Edit Step")
        if let state { status(state) }
      }
      Text(step.kind.subtitle)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Picker("Inspector section", selection: $tab) {
        ForEach(StepInspectorTab.allCases) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented)
      .buttonSizing(.flexible)
      .labelsHidden()
    }
  }

  private func status(_ state: StepExecutionState) -> some View {
    Button { tab = .result } label: {
      Label(state.displayName, systemImage: state.symbolName)
        .font(.caption.weight(.semibold))
        .foregroundStyle(state.tint)
        .symbolEffect(.pulse, isActive: state == .running)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(state.tint.opacity(0.13), in: Capsule())
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .fixedSize()
    .help("Show this step’s result")
  }
}

/// Traces a step's input and consumers. Each neighbor opens in the inspector.
struct StepDependencyTrail: View {
  let step: WorkflowStepDefinition
  let connections: WorkflowGraphBuilder.Connections
  let location: (WorkflowStepDefinition) -> String
  let onSelect: (WorkflowStepDefinition) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let input = connections.input {
        neighbor(input, role: "Input from")
        arrow
      } else if step.kind != .originalText {
        row(symbol: "doc.text", role: "Input from", title: "Original draft")
        arrow
      }
      row(symbol: step.kind.symbolName, role: "This step", title: step.displayLabel, current: true)
      arrow
      if connections.consumers.isEmpty {
        row(symbol: "flag.checkered", role: "Used by", title: "No other steps")
      } else {
        ForEach(connections.consumers) { consumer in
          neighbor(consumer, role: "Used by")
            .padding(.top, consumer.id == connections.consumers.first?.id ? 0 : 6)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var arrow: some View {
    Image(systemName: "arrow.down")
      .font(.system(size: 10, weight: .bold))
      .foregroundStyle(Color.accentColor)
      .frame(width: 28, height: 18)
      .accessibilityHidden(true)
  }

  private func neighbor(_ other: WorkflowStepDefinition, role: String) -> some View {
    Button { onSelect(other) } label: {
      HStack(spacing: 6) {
        row(symbol: other.kind.symbolName, role: "\(role) · \(location(other))", title: other.displayLabel)
        Image(systemName: "chevron.right")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.tertiary)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Inspect \(other.displayLabel)")
  }

  private func row(symbol: String, role: String, title: String, current: Bool = false) -> some View {
    HStack(spacing: 10) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(current ? Color.white : .secondary)
        .frame(width: 28, height: 28)
        .background(current ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary),
                    in: RoundedRectangle(cornerRadius: 8))
      VStack(alignment: .leading, spacing: 1) {
        Text(role)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Text(title)
          .font(.callout.weight(.medium))
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .combine)
  }
}

/// Chooses between the previous step's output and the text the card started with.
struct StepInputPicker: View {
  let previous: WorkflowStepDefinition
  let branch: PublishingPlatform?
  @Binding var depends: Bool

  private var start: String { branch == nil ? "Original draft" : "Split input" }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Read input from").font(.callout.weight(.medium))
      Picker("Read input from", selection: $depends) {
        Text("Previous step").tag(true)
        Text(start).tag(false)
      }
      .pickerStyle(.segmented)
      .buttonSizing(.flexible)
      .labelsHidden()
      Text(depends ? "Uses the output of “\(previous.displayLabel)”."
           : "Runs after “\(previous.displayLabel)” but ignores its output.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
