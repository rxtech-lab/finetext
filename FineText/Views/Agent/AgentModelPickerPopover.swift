import RxAgentSDK
import SwiftUI

/// FlowcyDraw/RxCode-style unified provider, model, reasoning effort, and Fast mode popover.
/// Supports Flowcy subscription models and every ready coding agent (Codex, Claude Code,
/// Google Antigravity, and enabled ACP profiles).
struct AgentModelPickerPopover: View {
  let chat: StudioAgentChat
  let present: (StudioAgentChat.Sheet) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var choosingModel = false
  @State private var highlight: Choice?
  @FocusState private var listFocused: Bool
  /// The level under the slider's knob. It is only chosen on release, because the composer's label
  /// anchors this popover and changing it mid-drag would move the slider under the pointer.
  @GestureState private var draggedEffort: String?

  private var local: StudioLocalAgents { chat.local }

  private var hasControls: Bool {
    chat.source == .local && (!local.levels.isEmpty || local.fastDefault != nil)
  }

  private enum Choice: Hashable {
    case flowcy(String)
    case local(AgentClientID, String?)
  }

  private var selected: Choice {
    switch chat.source {
    case .flowcy: .flowcy(chat.flowcyModel)
    case .local: .local(local.clientID, local.model)
    }
  }

  private var choices: [Choice] {
    var result = chat.flowcy.models.map { Choice.flowcy($0.modelId) }
    for group in local.groups {
      if group.models.isEmpty {
        result.append(.local(group.id, nil))
      } else {
        result += group.models.map { .local(group.id, $0.id) }
      }
    }
    return result
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if chat.source == .local {
        accountMenu
          .padding(.horizontal, 12)
          .padding(.top, 10)
      }
      if choosingModel || !hasControls {
        modelList
      } else {
        thinkingSettings
      }
    }
    .buttonStyle(.plain)
    .frame(width: 288)
    .disabled(chat.busy)
    .task {
      async let localTask: Void = local.prepare()
      async let flowcyTask: Void = chat.refreshFlowcy()
      _ = await (localTask, flowcyTask)
    }
  }

  private var accountMenu: some View {
    let accountName = local.manager.readiness(for: local.clientID).activeAccountName ?? "Default"
    return Menu {
      Button("Manage Coding Agents…", systemImage: "gearshape") { present(.agents) }
      Button("Flowcy Subscription…", systemImage: "person.crop.circle") { present(.flowcy) }
    } label: {
      HStack(spacing: 5) {
        Text(accountName.prefix(1).uppercased())
          .font(.system(size: 8, weight: .bold, design: .rounded))
          .foregroundStyle(.white)
          .frame(width: 16, height: 16)
          .background(.indigo.gradient, in: Circle())
          .accessibilityHidden(true)
        Text(accountName)
          .lineLimit(1)
          .truncationMode(.tail)
        Image(systemName: "chevron.down")
          .font(.system(size: 8, weight: .bold))
          .foregroundStyle(.secondary)
      }
      .font(.caption.weight(.medium))
      .padding(.leading, 3)
      .padding(.trailing, 8)
      .padding(.vertical, 3)
      .background(.primary.opacity(0.07), in: Capsule())
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.plain)
    .help(local.name)
  }

  private var thinkingSettings: some View {
    let effort = draggedEffort ?? local.effort
    return VStack(spacing: 10) {
      VStack(spacing: 2) {
        Text(chat.effortLabel(for: effort) ?? "Fast mode")
          .font(.headline)
          .foregroundStyle(local.effortTint(for: effort))
          .lineLimit(1)
          .padding(.horizontal, 28)
          .frame(maxWidth: .infinity)
          .overlay(alignment: .leading) {
            if let initial = local.fastDefault {
              let fast = local.fast ?? initial
              Button {
                local.fast = !fast
                chat.remember()
              } label: {
                Image(systemName: fast ? "bolt.fill" : "bolt")
                  .foregroundStyle(fast ? Color.orange : .secondary)
                  .frame(width: 24, height: 24)
                  .contentShape(Rectangle())
              }
              .help("Fast mode")
              .accessibilityLabel("Fast mode")
            }
          }
          .overlay(alignment: .trailing) {
            Button("Reset", systemImage: "arrow.counterclockwise") {
              local.fast = nil
              local.effort = nil
              chat.remember()
            }
            .labelStyle(.iconOnly)
            .help("Restore defaults")
            .disabled(local.fast == nil && local.effort == nil)
          }

        Button {
          choosingModel = true
        } label: {
          HStack(spacing: 4) {
            Text(local.modelName)
              .lineLimit(1)
              .truncationMode(.middle)
            Image(systemName: "chevron.right")
              .font(.caption2.weight(.semibold))
          }
          .contentShape(Rectangle())
        }
        .help("Select model")
      }
      .foregroundStyle(.secondary)

      if local.levels.count > 1 {
        AgentEffortSlider(local: local, dragged: $draggedEffort, changed: chat.remember)
      } else if let only = local.levels.first {
        Button(only.displayName) {
          local.effort = only.id
          chat.remember()
        }
        .buttonStyle(.bordered)
        .disabled(only.id == local.effort)
      }
    }
    .padding(14)
  }

  private func choose(_ choice: Choice) {
    highlight = nil
    switch choice {
    case .flowcy(let id):
      chat.choose(flowcy: id)
    case .local(let client, let id):
      guard let group = local.groups.first(where: { $0.id == client }) else { return }
      local.select(group, model: id)
      chat.choose(.local)
      choosingModel = false
      if hasControls { return }
    }
    dismiss()
  }

  private var modelList: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        if hasControls {
          Button("Back to settings", systemImage: "chevron.left") {
            highlight = nil
            choosingModel = false
          }
        }
        Text("Select model").font(.headline)
        Spacer()
        if local.loading || chat.flowcy.loadingModels {
          ProgressView().controlSize(.small)
        }
        if chat.source != .local {
          Button("Flowcy subscription", systemImage: "person.crop.circle") { present(.flowcy) }
            .help("Flowcy subscription & usage")
          Button("Manage Coding Agents", systemImage: "gearshape") { present(.agents) }
            .help("Manage Coding Agents")
        }
      }
      .labelStyle(.iconOnly)
      .padding(.horizontal, 10)
      .padding(.top, 6)

      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 1) {
            heading("Flowcy Subscription")
            if !chat.flowcy.isSignedIn {
              Button("Sign in to Flowcy…") {
                present(.flowcy)
              }
              .foregroundStyle(.tint)
              .padding(.horizontal, 10)
              .frame(height: 28)
            } else if chat.flowcy.models.isEmpty && !chat.flowcy.loadingModels {
              Button("Refresh Flowcy models") {
                Task { await chat.refreshFlowcy() }
              }
              .foregroundStyle(.tint)
              .padding(.horizontal, 10)
              .frame(height: 28)
            } else {
              ForEach(chat.flowcy.models) { model in
                row(.flowcy(model.modelId), title: model.alias)
              }
            }

            ForEach(local.groups) { group in
              divider
              heading(group.name)
              if group.models.isEmpty {
                row(.local(group.id, nil), title: "Agent default")
              } else {
                ForEach(group.models) { model in
                  row(.local(group.id, model.id), title: model.displayName)
                }
              }
            }

            if local.groups.isEmpty {
              divider
              heading("Coding Agents")
              if local.loading || !local.manager.hasLoaded {
                Text("Checking coding agents…")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .padding(.horizontal, 10)
                  .padding(.vertical, 6)
              } else {
                Button("Manage Coding Agents…") {
                  present(.agents)
                }
                .foregroundStyle(.tint)
                .padding(.horizontal, 10)
                .frame(height: 28)
              }
            }
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .onAppear { listFocused = true }
        .onChange(of: choices, initial: true) { _, available in
          if let highlight, available.contains(highlight) { return }
          highlight = nil
          proxy.scrollTo(selected, anchor: .center)
        }
        .onKeyPress(keys: [.upArrow, .downArrow, .return]) { key in
          let options = choices
          guard !options.isEmpty else { return .ignored }
          let index = options.firstIndex(of: highlight ?? selected)
          if key.key == .return {
            guard let index else { return .ignored }
            choose(options[index])
          } else {
            let step = key.key == .upArrow ? -1 : 1
            let start = index ?? (step == 1 ? -1 : 0)
            let next = options[(start + step + options.count) % options.count]
            highlight = next
            proxy.scrollTo(next)
          }
          return .handled
        }
      }
    }
    .padding(8)
    .frame(height: 360)
  }

  private var divider: some View {
    Rectangle()
      .fill(.primary.opacity(contrast == .increased ? 0.55 : 0.25))
      .frame(height: 1)
      .padding(.horizontal, 10)
      .padding(.top, 8)
      .accessibilityHidden(true)
  }

  private func heading(_ name: String) -> some View {
    Text(name)
      .font(.subheadline.weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 10)
      .padding(.top, 8)
  }

  private func row(_ choice: Choice, title: String) -> some View {
    Button {
      choose(choice)
    } label: {
      HStack {
        Text(title)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 4)
        if selected == choice {
          Image(systemName: "checkmark")
            .fontWeight(.medium)
        }
      }
      .padding(.horizontal, 10)
      .frame(height: 28)
      .background(.primary.opacity(highlight == choice ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 8))
      .contentShape(Rectangle())
    }
    .id(choice)
    .onHover { inside in
      if inside { highlight = choice }
      else if highlight == choice { highlight = nil }
    }
    .help(title)
  }
}

private struct AgentEffortSlider: View {
  let local: StudioLocalAgents
  let dragged: GestureState<String?>
  let changed: () -> Void
  @FocusState private var focused: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var effort: String? { dragged.wrappedValue ?? local.effort }
  private var selected: Int? { local.levels.firstIndex { $0.id == effort } }
  private var last: Int { max(0, local.levels.count - 1) }
  private var index: Int { selected ?? last / 2 }

  private func level(_ value: Int) -> String? {
    local.levels.isEmpty ? nil : local.levels[min(max(0, value), last)].id
  }

  private func select(_ value: Int) {
    guard let id = level(value), id != local.effort else { return }
    local.effort = id
    changed()
  }

  var body: some View {
    let size: CGFloat = 26
    let tint = local.effortTint(for: effort)
    GeometryReader { proxy in
      let step = max(1, proxy.size.width - size) / CGFloat(max(1, last))
      let offset = CGFloat(index) * step
      let position = { (drag: DragGesture.Value) in Int(((drag.location.x - size / 2) / step).rounded()) }
      ZStack(alignment: .leading) {
        Capsule().fill(tint.opacity(0.14))
        if selected != nil {
          Capsule().fill(tint).frame(width: offset + size)
        }
        ForEach(local.levels.indices, id: \.self) { tick in
          Circle()
            .fill(tick < (selected ?? 0) ? Color.white.opacity(0.65) : .secondary.opacity(0.6))
            .frame(width: 4, height: 4)
            .offset(x: (size - 4) / 2 + CGFloat(tick) * step)
        }
        Circle()
          .fill(.white)
          .frame(width: size, height: size)
          .overlay {
            if focused { Circle().strokeBorder(tint.opacity(0.65), lineWidth: 2) }
          }
          .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
          .offset(x: offset)
      }
      .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: selected)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .updating(dragged) { drag, effort, _ in effort = level(position(drag)) }
          .onChanged { _ in focused = true }
          .onEnded { select(position($0)) }
      )
    }
    .frame(height: size)
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onAppear { focused = true }
    .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
      select(index + (key.key == .leftArrow ? -1 : 1))
      return .handled
    }
    .help(selected.flatMap { local.levels[$0].levelDescription } ?? "Reasoning effort")
  }
}
