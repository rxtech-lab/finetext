import RxAuthSwift
import RxAuthSwiftUI
import SwiftUI

extension FlowcyAccount {
  /// Rewrites and flows use the model chosen in the assistant.
  var textModelID: String? {
    let saved = StudioAgentChat.savedFlowcyModel
    return models.contains { $0.modelId == saved } ? saved : models.first?.modelId
  }
}

struct MobileSettings: View {
  @Environment(MobileStudio.self) private var studio
  @State private var editingModel = false
  @AppStorage(DefaultsKey.maxParallelSteps, store: DefaultsKey.store)
  private var maxParallelSteps = DefaultsKey.defaultMaxParallelSteps

  var body: some View {
    let flowcy = studio.providers.flowcy
    DismissableStack(title: "Settings") {
      List {
        Section {
          NavigationLink { FlowcyAccountView().navigationTitle("Flowcy") } label: {
            Label {
              VStack(alignment: .leading, spacing: 2) {
                Text("Flowcy")
                Text(flowcy.isSignedIn ? flowcy.accountName : LocalizableKey.flowcyNotSignedIn.string)
                  .font(.footnote).foregroundStyle(Color.secondary)
              }
            } icon: { Image(systemName: "cloud") }
          }
        } footer: { Text("Runs the assistant, rewrites, flows and web search on your Flowcy plan.") }
        Section {
          Button { editingModel = true } label: {
            Label {
              VStack(alignment: .leading, spacing: 2) {
                Text("Text Model").foregroundStyle(Color.primary)
                let model = DefaultsKey.store.string(forKey: MobileTextProvider.modelKey) ?? ""
                Text(model.isEmpty ? "Using Flowcy" : model).font(.footnote).foregroundStyle(Color.secondary)
              }
            } icon: { Image(systemName: "cpu") }
          }
        } footer: { Text("Add an OpenAI-compatible provider to use it for rewrites and flows instead of Flowcy.") }
        Section {
          Stepper(value: $maxParallelSteps, in: 1...Int.max) {
            LabeledContent(LocalizableKey.maxParallelSteps.string, value: maxParallelSteps.formatted())
          }
          .sensoryFeedback(.selection, trigger: maxParallelSteps)
        } header: { Text(LocalizableKey.flows.string) } footer: { Text(LocalizableKey.parallelStepsHint.string) }
        Section {
          let sync = CloudSync.shared
          Label {
            VStack(alignment: .leading, spacing: 2) {
              Text(sync.title)
              Text(sync.detail).font(.footnote).foregroundStyle(Color.secondary)
            }
          } icon: { Image(systemName: sync.symbolName).foregroundStyle(sync.hasFailed ? Color.orange : .accentColor) }
        } footer: { Text("Media Library, accounts, flow runs and Quick Edit history stay on this device.") }
      }
    }
    .sheet(isPresented: $editingModel) { ProviderSettings() }
  }
}

/// Account, models and plan usage. Shown in Settings and from the assistant.
struct FlowcyAccountView: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(StudioAgentChat.self) private var chat
  @State private var signingIn = false
  @State private var signingOut = false

  var body: some View {
    let flowcy = studio.providers.flowcy
    List {
      Section {
        if flowcy.isSignedIn {
          Label(LocalizableKey.flowcySignedInAs.format(flowcy.accountName), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
          Button(LocalizableKey.flowcySignOut.string, role: .destructive) { signingOut = true }
        } else {
          Label(LocalizableKey.flowcyNotSignedIn.string, systemImage: "person.crop.circle.badge.xmark").foregroundStyle(.secondary)
          Button(LocalizableKey.flowcySignIn.string) { signingIn = true }.disabled(!flowcy.isConfigured)
        }
      } header: { Text(LocalizableKey.flowcyAccount.string) } footer: {
        Text(flowcy.isConfigured ? "Runs the assistant, rewrites, flows and web search on your Flowcy plan." : LocalizableKey.flowcyNotConfigured.string)
      }
      if flowcy.isSignedIn {
        Section {
          if flowcy.models.isEmpty {
            Text(flowcy.loadingModels ? LocalizableKey.loadingModels.string : LocalizableKey.flowcyNoModels.string).foregroundStyle(.secondary)
          } else {
            Picker("Model", selection: Binding(get: { chat.flowcyModel }, set: { chat.choose(flowcy: $0) })) {
              ForEach(flowcy.models) { Text($0.alias).tag($0.modelId) }
            }
          }
        } header: { Text(LocalizableKey.flowcyModels.string) } footer: {
          if let error = flowcy.modelError { Text(error).foregroundStyle(.red) } else { Text("Used by the assistant, rewrites and flows.") }
        }
        Section {
          if flowcy.usage.isEmpty {
            Text(flowcy.loadingUsage ? LocalizableKey.flowcyUsageLoading.string : LocalizableKey.flowcyUsageEmpty.string).foregroundStyle(.secondary)
          }
          ForEach(flowcy.usage) { usage($0) }
        } header: { Text(LocalizableKey.flowcyUsage.string) } footer: {
          if let error = flowcy.usageError { Text(error).foregroundStyle(.red) } else { Text(LocalizableKey.flowcyUsageHint.string) }
        }
      }
    }
    .refreshable { await chat.refreshFlowcy() }
    .task { await chat.refreshFlowcy() }
    .sheet(isPresented: $signingIn) {
      FlowcySignIn {
        studio.feedback.show(LocalizableKey.flowcySignedIn.string)
        Task { await chat.refreshFlowcy() }
      }
    }
    .confirmationDialog(LocalizableKey.flowcySignOutConfirm.string, isPresented: $signingOut, titleVisibility: .visible) {
      Button(LocalizableKey.flowcySignOut.string, role: .destructive) {
        studio.feedback.show(LocalizableKey.flowcySigningOut.string, working: true)
        Task {
          await flowcy.signOut()
          studio.feedback.show(LocalizableKey.flowcySignedOut.string)
        }
      }
    } message: { Text(LocalizableKey.flowcySignOutMessage.string) }
  }

  private func usage(_ meter: FlowcyAccount.UsageMeter) -> some View {
    let title = switch meter.key {
    case "agent_cost_5h": LocalizableKey.flowcyUsage5h.string
    case "agent_cost_7d": LocalizableKey.flowcyUsage7d.string
    case "agent_cost_30d": LocalizableKey.flowcyUsage30d.string
    default: meter.key
    }
    return VStack(alignment: .leading, spacing: 6) {
      LabeledContent(title) {
        if let fraction = meter.fraction { Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
      }
      if let fraction = meter.fraction {
        ProgressView(value: fraction).tint(fraction >= 0.9 ? .red : fraction >= 0.7 ? .orange : .accentColor)
      }
      if let resets = meter.resetsAt {
        Text(LocalizableKey.flowcyUsageResets.format(resets.formatted(.relative(presentation: .named)))).font(.caption).foregroundStyle(Color.secondary)
      }
    }
  }
}

private extension FlowcyAccount {
  var accountName: String { user?.email ?? user?.name ?? user?.id ?? "" }
}

private struct FlowcySignIn: View {
  @Environment(MobileStudio.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let onSignedIn: () -> Void

  var body: some View {
    let flowcy = studio.providers.flowcy
    NavigationStack {
      RxSignInView(
        manager: flowcy.manager,
        appearance: RxSignInAppearance(icon: .systemImage("wand.and.sparkles"),
                                       title: LocalizedStringKey(LocalizableKey.flowcySignInTitle.string),
                                       subtitle: LocalizedStringKey(LocalizableKey.flowcySignInSubtitle.string),
                                       accentColor: .accentColor),
        style: .native,
        onAuthSuccess: {
          flowcy.didSignIn()
          onSignedIn()
          dismiss()
        },
        onAuthFailed: { _ in Haptics.failure() }
      )
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
    }
  }
}
