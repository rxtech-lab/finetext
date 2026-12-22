import SwiftUI

/// Interactive question card rendered when the agent invokes the `ask_user` tool.
/// Supports single-select, multi-select, optional option descriptions, and freeform custom answers.
struct AgentQuestionCardView: View {
  let prompt: AgentQuestionPrompt
  let onSubmit: ([[String]]) -> Void
  let onCancel: () -> Void

  @State private var selections: [UUID: Set<String>] = [:]
  @State private var customAnswers: [UUID: String] = [:]

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        Image(systemName: "questionmark.bubble.fill")
          .font(.callout.weight(.semibold))
          .foregroundStyle(Color.accentColor)
        Text(prompt.questions.count == 1 ? "Agent needs your input" : "Agent has \(prompt.questions.count) questions")
          .font(.callout.weight(.semibold))
        Spacer()
        Button("Skip") {
          onCancel()
        }
        .buttonStyle(.plain)
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
      }

      Divider()

      ForEach(Array(prompt.questions.enumerated()), id: \.element.id) { index, item in
        if index > 0 { Divider().opacity(0.6) }
        questionBlock(item)
      }

      HStack {
        Text("Your answer goes directly back to the agent.")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Submit Answer") {
          submit()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.regular)
        .disabled(!canSubmit)
      }
    }
    .padding(14)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 1))
    .shadow(color: .black.opacity(0.08), radius: 10, y: 3)
  }

  private func questionBlock(_ item: AgentQuestionItem) -> some View {
    let selected = selections[item.id] ?? []
    let customBinding = Binding(
      get: { customAnswers[item.id] ?? "" },
      set: { customAnswers[item.id] = $0 }
    )

    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        if let header = item.header, !header.isEmpty {
          Text(header)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
        }
        if item.allowMultiple {
          Text("Select one or more")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }

      Text(item.question)
        .font(.callout.weight(.medium))
        .fixedSize(horizontal: false, vertical: true)

      if !item.options.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(item.options) { option in
            let isSelected = selected.contains(option.label)
            Button {
              toggle(option.label, for: item)
            } label: {
              HStack(alignment: .top, spacing: 10) {
                Image(systemName: iconName(isSelected: isSelected, multiple: item.allowMultiple))
                  .font(.callout)
                  .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                  .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                  Text(option.label)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                  if let description = option.description, !description.isEmpty {
                    Text(description)
                      .font(.caption)
                      .foregroundStyle(.secondary)
                      .multilineTextAlignment(.leading)
                  }
                }
                Spacer(minLength: 0)
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 8)
              .background(
                isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                  .strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08))
              )
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }

      TextField("Or type a custom answer…", text: customBinding)
        .textFieldStyle(.roundedBorder)
        .font(.callout)
        .onSubmit {
          if canSubmit { submit() }
        }
    }
  }

  private func iconName(isSelected: Bool, multiple: Bool) -> String {
    if multiple {
      return isSelected ? "checkmark.square.fill" : "square"
    }
    return isSelected ? "largecircle.fill.circle" : "circle"
  }

  private func toggle(_ label: String, for item: AgentQuestionItem) {
    var set = selections[item.id] ?? []
    if item.allowMultiple {
      if set.contains(label) {
        set.remove(label)
      } else {
        set.insert(label)
      }
    } else {
      set = set.contains(label) ? [] : [label]
    }
    selections[item.id] = set
  }

  private var canSubmit: Bool {
    prompt.questions.allSatisfy { item in
      let picked = selections[item.id] ?? []
      let custom = (customAnswers[item.id] ?? "").trimmed
      return !picked.isEmpty || !custom.isEmpty
    }
  }

  private func submit() {
    let result: [[String]] = prompt.questions.map { item in
      var answers = item.options.map(\.label).filter { (selections[item.id] ?? []).contains($0) }
      let custom = (customAnswers[item.id] ?? "").trimmed
      if !custom.isEmpty { answers.append(custom) }
      return answers
    }
    onSubmit(result)
  }
}
