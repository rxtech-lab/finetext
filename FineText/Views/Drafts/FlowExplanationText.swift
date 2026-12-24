import SwiftUI

struct FlowExplanationText: View {
  let plan: FlowExplainer.Plan
  @State private var result: (plan: FlowExplainer.Plan, text: String)?

  var body: some View {
    let text = FlowExplainer.cached(plan) ?? (result?.plan == plan ? result?.text : nil)
    Text(text ?? plan.fallback)
      .font(.caption)
      .foregroundStyle(Color.secondary)
      .fixedSize(horizontal: false, vertical: true)
      .help(plan.stepNames)
      .task(id: plan) {
        guard let text = await FlowExplainer.explain(plan), !Task.isCancelled else { return }
        withAnimation { result = (plan, text) }
      }
  }
}
