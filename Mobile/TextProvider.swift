import SwiftData
import SwiftUI

struct MobileTextProvider: WorkflowStepExecutor {
  static let urlKey = "mobile.endpoint"
  static let modelKey = "mobile.model"
  static let secretKey = "mobile.token"
  static let id = UUID(uuidString: "BFC685B2-11AC-4D9F-9317-73ADE51AA1B4")!
  let endpoint: String
  let model: String
  let catalog: PresetCatalog
  /// Set when Flowcy writes the text. A provider added in Settings comes first.
  private let flowcy: FlowcyAccount?

  @MainActor init(flowcy account: FlowcyAccount) {
    let endpoint = DefaultsKey.store.string(forKey: Self.urlKey) ?? ""
    let model = DefaultsKey.store.string(forKey: Self.modelKey) ?? ""
    let custom = !endpoint.isEmpty && !model.isEmpty
    self.endpoint = endpoint
    flowcy = !custom && account.isSignedIn && !account.models.isEmpty ? account : nil
    self.model = custom || flowcy == nil ? model : account.textModelID ?? ""
    catalog = PresetStore().catalog
  }

  var isReady: Bool { flowcy != nil || (!model.isEmpty && !endpoint.isEmpty) }
  var modelRef: ModelRef { ModelRef(providerID: flowcy == nil ? Self.id : Self.flowcyID, modelID: model) }
  /// The same provider ID the Mac app records for Flowcy.
  private static let flowcyID = UUID(uuidString: "F10C0000-0000-4000-8000-00000000F10C")!

  static func supports(_ step: WorkflowStepDefinition) -> Bool {
    [.originalText, .splitByPlatform, .translate, .rewrite, .humanize, .compose, .composePost, .updateDraft, .loop].contains(step.kind)
  }

  func generate(_ prompt: String, onDelta: @escaping @MainActor @Sendable (String) -> Void = { _ in }) async throws -> String {
    if let flowcy {
      return try await flowcy.streamChat(modelID: model, messages: [ChatMessage(role: "user", content: prompt)], onDelta: onDelta).trimmed
    }
    guard isReady else { throw CheckError("Sign in to Flowcy or add a text model in Settings first.") }
    let client = try OpenAIClient(baseURL: endpoint, apiKey: Keychain.get(account: Self.secretKey))
    let result = try await client.streamChat(model: model, messages: [ChatMessage(role: "user", content: prompt)], onDelta: onDelta)
    guard !result.trimmed.isEmpty else { throw APIError.empty }
    return result.trimmed
  }

  func check(_ input: StepExecutionInput, client: EvidenceClient) async throws -> (markup: String, references: [VerifiedClaimPayload]) {
    let (markup, references) = try await ResearchService.check(input, client: client) { try await generate($0) }
    return (markup, references)
  }

  func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
    let step = input.step
    let text = input.upstreamText
    switch step.kind {
    case .originalText, .splitByPlatform, .compose, .composePost, .updateDraft:
      return StepExecutionOutput(text: text)
    case .translate:
      let language = Language.named(code: step.targetLanguageCode ?? "en")
      let prompt = "Translate into \(language.name). Preserve formatting and links. Return only the translation.\n\(step.instructions)\n\n\(text)"
      return StepExecutionOutput(text: try await generate(prompt), modelID: model)
    case .loop:
      var output = LoopCheck.output(from: try await generate(LoopCheck.prompt(for: input)), for: input)
      output.modelID = model
      return output
    case .rewrite, .humanize:
      let instructions = LoopCheck.instructions(step.instructions, feedback: input.loopFeedback)
      let presets = step.customPlatform.map { RewritePresets(custom: $0, presetID: step.presetID) }
        ?? RewritePresets(platform: step.branchPlatform, presetID: step.presetID, catalog: catalog)
      let format = PlatformFormattingPolicy.preferredFormat(for: step.branchPlatform, presetID: step.presetID,
                                                           instructions: step.instructions, override: step.outputFormat)
      let tone = step.toneRaw.flatMap(Tone.init(rawValue:)) ?? presets.defaultTone
      let prompt = presets.prompt(for: text, platform: step.branchPlatform, tone: tone, format: format,
                                  instructions: step.kind == .humanize ? "Use natural conversational language. \(instructions)" : instructions,
                                  targetLanguageCode: step.targetLanguageCode, wordLimit: step.wordLimit)
      let output = try await generate(prompt)
      let normalized = PlatformFormattingPolicy.normalizeOutput(output, for: format, fields: presets.selected?.preset.fields)
      if let limit = step.wordLimit, RewriteWordLimit.count(normalized) > limit {
        throw CheckError("The model exceeded the \(limit)-word limit.")
      }
      return StepExecutionOutput(text: normalized, modelID: model)
    default: throw WorkflowEngineError.unavailableStep
    }
  }

  func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
    throw WorkflowEngineError.unavailableStep
  }
}

struct ProviderSettings: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(Feedback.self) private var feedback
  @State private var endpoint = DefaultsKey.store.string(forKey: MobileTextProvider.urlKey) ?? ""
  @State private var model = DefaultsKey.store.string(forKey: MobileTextProvider.modelKey) ?? ""
  @State private var token = Keychain.get(account: MobileTextProvider.secretKey)

  var body: some View {
    EditorSheet(title: "Text Model", save: save) {
      Section {
        TextField("Base URL", text: $endpoint).keyboardType(.URL).textContentType(.URL)
        TextField("Model ID", text: $model)
        SecureField("API key (optional)", text: $token)
      } header: { Text("OpenAI-compatible provider") } footer: {
        Text("Quick Edit and generation steps send text to this provider and may incur charges. Keys are stored in Keychain. You can write, compose and share locally without a model.")
      }
      .autocorrectionDisabled().textInputAutocapitalization(.never)
      Button("Clear Settings", role: .destructive) { endpoint = ""; model = ""; token = "" }
    }
  }

  private func save() {
    if !endpoint.trimmed.isEmpty || !model.trimmed.isEmpty || !token.isEmpty {
      guard let url = URL(string: endpoint.trimmed), let host = url.host, !model.trimmed.isEmpty,
            url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
      else { feedback.show("Enter an HTTPS base URL and a model ID.", error: true); return }
    }
    Keychain.set(token.trimmed, account: MobileTextProvider.secretKey)
    guard Keychain.get(account: MobileTextProvider.secretKey) == token.trimmed else {
      feedback.show("Couldn’t save the model key in Keychain.", error: true)
      return
    }
    DefaultsKey.store.set(endpoint.trimmed, forKey: MobileTextProvider.urlKey)
    DefaultsKey.store.set(model.trimmed, forKey: MobileTextProvider.modelKey)
    feedback.show("Settings saved")
    dismiss()
  }
}

struct QuickEditHistory: View {
  @Query(sort: \RefinementSession.updatedAt, order: .reverse) private var history: [RefinementSession]
  @State private var editing = false

  var body: some View {
    List(history) { session in
      NavigationLink {
        List {
          Section("Original") { Text(session.originalText) }
          ForEach(session.sortedRewrites) { rewrite in
            Section(rewrite.platformTitle) {
              Text(rewrite.plainOutput)
              ShareLink(item: rewrite.plainOutput)
            }
          }
        }.textSelection(.enabled).navigationTitle("Quick Edit")
      } label: { Text(session.title).lineLimit(2) }
    }
    .overlay {
      if history.isEmpty {
        ContentUnavailableView("No edits yet", systemImage: "wand.and.stars",
                               description: Text("Use the plus button to rewrite a passage for a platform."))
      }
    }
    .toolbar { Button("New Quick Edit", systemImage: "plus") { editing = true } }
    .sheet(isPresented: $editing) { QuickEdit() }
  }
}

private struct QuickEdit: View {
  @Environment(\.modelContext) private var context
  @Environment(\.storageHealth) private var health
  @Environment(\.dismiss) private var dismiss
  @Environment(Feedback.self) private var feedback
  @Environment(MobileStudio.self) private var studio
  @State private var text = ""
  @State private var platform = PublishingPlatform.x
  @State private var tone = Tone.natural
  @State private var working = false
  @State private var settings = false

  var body: some View {
    EditorSheet(title: "Quick Edit", action: "Rewrite", disabled: working || text.trimmed.isEmpty || !health.isPersistent,
                save: { working = true }) {
      TextField("Original text", text: $text, axis: .vertical).lineLimit(6...14)
      Picker("Platform", selection: $platform) {
        ForEach(PublishingPlatform.socialPlatforms) { Text($0.displayName).tag($0) }
      }
      Picker("Tone", selection: $tone) { ForEach(Tone.allCases) { Text($0.title).tag($0) } }
      Button("Model Settings") { settings = true }
    }
    .disabled(working)
    .overlay { if working { ProgressView("Rewriting…").padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
    .sheet(isPresented: $settings) { MobileSettings() }
    .task(id: working) {
      guard working else { return }
      defer { working = false }
      do {
        let provider = studio.textProvider()
        let presets = RewritePresets(platform: platform, presetID: platform.defaultPresetID, catalog: provider.catalog)
        let result = try await provider.generate(presets.prompt(for: text, platform: platform, tone: tone, format: platform.textFormat))
        try Task.checkCancellation()
        let session = RefinementSession()
        session.originalText = text
        let rewrite = RewriteItem(presetID: platform.defaultPresetID, tone: tone,
                                  model: provider.modelRef)
        rewrite.preset = presets.selected.map(PresetSnapshot.init)
        rewrite.output = result
        session.rewrites.append(rewrite)
        context.insert(session)
        if feedback.save(context, "Rewrite saved") { dismiss() }
      } catch { if !Task.isCancelled { feedback.show(error.localizedDescription, error: true) } }
    }
  }
}
