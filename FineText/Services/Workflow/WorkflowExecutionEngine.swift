import CryptoKit
import Foundation
import SwiftData

/// Inputs passed to a step executor during a `WorkflowRun`.
struct StepExecutionInput: Sendable {
  let runID: UUID
  let draftID: UUID
  let originalText: String
  let upstreamText: String
  let step: WorkflowStepDefinition
  let upstreamReferences: [VerifiedClaimPayload]
  let upstreamMediaIDs: [UUID]
  let existingFilmID: String?
  let existingItemID: String?
  let existingJobID: String?
}

/// Result returned by a step executor.
struct StepExecutionOutput: Sendable {
  var state: StepExecutionState = .completed
  var text: String = ""
  var correctionMarkup: String?
  var references: [VerifiedClaimPayload] = []
  var mediaAssets: [GeneratedMediaPayload] = []
  var externalFilmID: String?
  var externalItemID: String?
  var externalJobID: String?
  var errorMessage: String?
  var costUSD: Double?
  var inputTokens: Int?
  var outputTokens: Int?
  var modelID: String?
}

struct GeneratedMediaPayload: Sendable {
  let kind: MediaAssetKind
  let title: String
  let sourceURL: URL?
  let rawData: Data?
  let fileExtension: String
  let mimeType: String
  let source: MediaAssetSource
  let durationSeconds: Double?
  let filmStudioDocumentID: String?
  let filmStudioAssetID: String?
}

/// Strategy interface for executing individual workflow steps (live providers or test doubles).
protocol WorkflowStepExecutor: Sendable {
  func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput
  func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput
}

enum WorkflowEngineError: LocalizedError, Sendable {
  case temporaryStorageBlocksExternalOperation
  case missingFilmStudio(branch: String)
  case modelUnavailable(String)

  var errorDescription: String? {
    switch self {
    case .temporaryStorageBlocksExternalOperation:
      return "Paid generation and direct publishing are paused during a temporary session. Recover local storage or export your draft."
    case .modelUnavailable(let id):
      return "Model \(id) is unavailable. Choose another model or Automatic in the step inspector."
    case .missingFilmStudio(let branch):
      return "Your \(branch) branch requires Film Studio. Download Film Studio or import existing media."
    }
  }
}

/// Core DAG workflow execution engine: freezes config, runs topological steps, isolates branches, persists recovery state, and builds compositions without auto-publishing.
@MainActor final class WorkflowExecutionEngine {
  private let context: ModelContext
  private let mediaDirectory: URL
  let executor: any WorkflowStepExecutor
  var isPaused = false
  private(set) var activeExternalJobNotice: String?

  init(
    context: ModelContext,
    executor: any WorkflowStepExecutor,
    mediaDirectory: URL = ManagedMediaStore.defaultDirectory
  ) {
    self.context = context
    self.executor = executor
    self.mediaDirectory = mediaDirectory
  }

  /// Builds the effective steps for a draft run by combining a saved flow with any temporary draft branch overrides,
  /// WITHOUT mutating the saved `Workflow` or `WorkflowVersion`.
  static func effectiveSteps(
    from baseSteps: [WorkflowStepDefinition],
    enabledPlatforms: [PublishingPlatform],
    temporaryBranches: [TemporaryBranchOverride]
  ) -> [WorkflowStepDefinition] {
    var result = baseSteps
    let existingBranchPlatforms = Set(baseSteps.compactMap(\.branchPlatform))

    for temp in temporaryBranches where !existingBranchPlatforms.contains(temp.platform) {
      if let splitIdx = result.firstIndex(where: { $0.kind == .splitByPlatform }) {
        if !result[splitIdx].splitPlatforms.contains(temp.platform) {
          result[splitIdx].splitPlatforms.append(temp.platform)
        }
      }
      var order = 0
      if let lang = temp.languageCode, !lang.isEmpty {
        result.append(
          WorkflowStepDefinition(
            kind: .translate,
            title: "Translate → \(Language.named(code: lang).name)",
            branchPlatform: temp.platform,
            orderIndex: order,
            targetLanguageCode: lang
          )
        )
        order += 1
      }
      result.append(
        WorkflowStepDefinition(
          kind: .rewrite,
          title: "Rewrite",
          branchPlatform: temp.platform,
          orderIndex: order,
          instructions: temp.customInstructions.isEmpty ? "Adapt for \(temp.platform.displayName)." : temp.customInstructions,
          presetID: temp.platform.defaultPresetID
        )
      )
      if temp.includeMedia {
        result.append(
          WorkflowStepDefinition(
            kind: temp.platform.requiresVideo ? .generateVideo : .generateImage,
            title: temp.platform.requiresVideo ? "Generate video" : "Generate image",
            branchPlatform: temp.platform,
            orderIndex: order + 1,
            aspectRatio: temp.platform.defaultAspectRatio
          )
        )
      }
    }

    return result
  }

  /// Creates a new `WorkflowRun` with a frozen snapshot of steps & edges, or returns an existing resumable run.
  func createRun(
    for draft: ContentDraft,
    workflow: Workflow?,
    baseSteps: [WorkflowStepDefinition]
  ) throws -> WorkflowRun {
    let mergedSteps = Self.effectiveSteps(
      from: baseSteps,
      enabledPlatforms: draft.enabledPlatforms,
      temporaryBranches: draft.temporaryBranches
    )
    let edges = WorkflowGraphBuilder.deriveEdges(from: mergedSteps)
    _ = try WorkflowGraphValidator.topologicalOrder(steps: mergedSteps, edges: edges)

    let run = WorkflowRun(
      draftID: draft.id,
      workflowID: workflow?.id,
      workflowName: workflow?.name ?? "Custom Flow",
      workflowVersionNumber: workflow?.currentVersionNumber ?? 1,
      steps: mergedSteps,
      edges: edges,
      enabledPlatforms: draft.enabledPlatforms
    )
    context.insert(run)

    for step in run.activeSteps {
      let result = StepResult(runID: run.id, step: step)
      run.stepResults.append(result)
    }

    draft.latestRunID = run.id
    draft.updatedAt = .now
    if let workflow {
      workflow.usageCount += 1
      workflow.lastUsedAt = .now
    }
    try? context.save()
    return run
  }

  /// Marks dependent downstream step results as `.outdated` when a specific step is edited or regenerated,
  /// leaving unrelated completed branches completely untouched.
  func markDownstreamOutdated(in run: WorkflowRun, afterChangedStepID stepID: UUID) {
    let downstream = WorkflowGraphValidator.downstreamStepIDs(from: stepID, edges: run.frozenEdges)
    for result in run.stepResults where downstream.contains(result.stepID) {
      if result.state == .completed || result.state == .needsReview {
        result.state = .outdated
      }
    }
    run.updatedAt = .now
    try? context.save()
  }

  /// Runs or resumes a `WorkflowRun`. Never repeats already-completed steps with matching input & config hashes.
  /// Always stops at creating/updating `PlatformComposition` records — NEVER auto-publishes.
  @discardableResult
  func execute(
    run: WorkflowRun,
    originalText: String,
    storageHealth: StorageHealth
  ) async throws -> [PlatformComposition] {
    let activeSteps = run.activeSteps
    let activeIDs = Set(activeSteps.map(\.id))
    let activeEdges = run.frozenEdges.filter { activeIDs.contains($0.fromStepID) && activeIDs.contains($0.toStepID) }
    let orderedIDs = try WorkflowGraphValidator.topologicalOrder(steps: activeSteps, edges: activeEdges)
    let stepByID = Dictionary(uniqueKeysWithValues: activeSteps.map { ($0.id, $0) })

    // Ensure every active step has a StepResult row.
    for step in activeSteps where run.result(for: step.id) == nil {
      let created = StepResult(runID: run.id, step: step)
      run.stepResults.append(created)
    }

    run.status = .running
    run.updatedAt = .now
    isPaused = false
    try? context.save()

    var blockedBranches = Set<PublishingPlatform>()
    var sharedBlocked = false

    for stepID in orderedIDs {
      guard let step = stepByID[stepID], let result = run.result(for: stepID) else { continue }

      if isPaused {
        run.status = .paused
        if run.stepResults.contains(where: { $0.externalJobID != nil && $0.state == .running }) {
          activeExternalJobNotice = "Paused new steps. Existing cloud Film Studio jobs will continue running."
        }
        try? context.save()
        break
      }

      // Skip downstream steps of a blocked branch while allowing independent branches to proceed!
      if sharedBlocked {
        continue
      }
      if let branch = step.branchPlatform, blockedBranches.contains(branch) {
        continue
      }

      // Compute upstream inputs
      let parentIDs = activeEdges.filter { $0.toStepID == stepID }.map(\.fromStepID)
      let parentResults = parentIDs.compactMap { run.result(for: $0) }
      let upstreamText = parentResults.last(where: { !$0.outputText.isEmpty })?.outputText ?? originalText
      let upstreamMediaIDs = parentResults.flatMap(\.outputMediaAssetIDs)
      let inputHash = Self.hashInputs(text: upstreamText, mediaIDs: upstreamMediaIDs, stepConfig: step.configurationFingerprint)

      // Resume guard: never repeat an already completed step whose inputs and settings haven't changed.
      if result.state == .completed && result.inputVersionHash == inputHash && result.configFingerprint == step.configurationFingerprint {
        continue
      }
      if result.state == .needsReview && result.inputVersionHash == inputHash {
        if let branch = step.branchPlatform { blockedBranches.insert(branch) } else { sharedBlocked = true }
        continue
      }
      if result.state == .skipped {
        continue
      }

      // Storage health enforcement: pause paid/external operations during temporary sessions.
      if !storageHealth.isPersistent && step.kind.isPaidOrExternal {
        result.state = .failed
        result.errorMessage = WorkflowEngineError.temporaryStorageBlocksExternalOperation.localizedDescription
        if let branch = step.branchPlatform { blockedBranches.insert(branch) } else { sharedBlocked = true }
        try? context.save()
        continue
      }

      // Built-in structural steps execute synchronously without external calls.
      if step.kind == .originalText {
        result.outputText = originalText
        result.inputVersionHash = inputHash
        result.configFingerprint = step.configurationFingerprint
        result.state = .completed
        result.completedAt = .now
        try? context.save()
        continue
      }
      if step.kind == .splitByPlatform {
        result.outputText = upstreamText
        result.outputMediaAssetIDs = upstreamMediaIDs
        result.inputVersionHash = inputHash
        result.configFingerprint = step.configurationFingerprint
        result.state = .completed
        result.completedAt = .now
        try? context.save()
        continue
      }

      let previous = fetchReferences(for: run.id)
      let existingRefs = previous.filter { ref in
        guard let source = stepByID[ref.stepID], source.kind.isWritingCheck,
              run.result(for: ref.stepID)?.state == .completed else { return false }
        return WorkflowGraphValidator.downstreamStepIDs(from: ref.stepID, edges: activeEdges).contains(stepID)
      }
      let input = StepExecutionInput(
        runID: run.id,
        draftID: run.draftID,
        originalText: originalText,
        upstreamText: upstreamText,
        step: step,
        upstreamReferences: existingRefs.map(\.payload),
        upstreamMediaIDs: upstreamMediaIDs,
        existingFilmID: result.externalFilmID,
        existingItemID: result.externalItemID,
        existingJobID: result.externalJobID
      )

      result.state = .running
      result.startedAt = .now
      result.errorMessage = nil
      result.progressLabel = "Running \(step.displayLabel)…"
      try? context.save()

      do {
        let output: StepExecutionOutput
        // If this step was previously interrupted with an external job ID, check/resume instead of issuing a second request!
        if result.externalJobID != nil {
          output = try await executor.resumeOrVerify(input)
        } else {
          output = try await executor.execute(input)
        }

        // Persist references (and detect any new factual claims added by a rewrite).
        var allNewRefs = output.references
        if step.kind == .rewrite && !output.text.isEmpty {
          allNewRefs.append(contentsOf: ResearchService.detectNewClaimsInRewrite(originalText: originalText, rewrittenText: output.text))
        }
        for old in previous where old.stepID == step.id { context.delete(old) }
        for ref in allNewRefs {
          let record = ResearchReference(
            runID: run.id,
            stepID: step.id,
            claimText: ref.claimText,
            status: ref.status,
            summary: ref.summary,
            sourceTitle: ref.sourceTitle,
            sourceURL: ref.sourceURL,
            supportingPassage: ref.supportingPassage
          )
          record.conflictingSourceTitle = ref.conflictingSourceTitle
          record.conflictingSourceURL = ref.conflictingSourceURL
          record.conflictingPassage = ref.conflictingPassage
          record.introducedByRewrite = ref.introducedByRewrite
          context.insert(record)
        }

        // Copy generated media into FineText's managed media library.
        var savedMediaIDs = upstreamMediaIDs
        for payload in output.mediaAssets {
          if let asset = try persistMediaAsset(payload, draftID: run.draftID, runID: run.id) {
            savedMediaIDs.append(asset.id)
          }
        }

        result.correctionMarkup = output.correctionMarkup
        result.outputText = output.text.isEmpty ? upstreamText : output.text
        result.outputMediaAssetIDs = savedMediaIDs
        result.externalFilmID = output.externalFilmID ?? result.externalFilmID
        result.externalItemID = output.externalItemID ?? result.externalItemID
        result.externalJobID = output.externalJobID ?? result.externalJobID
        result.errorMessage = output.errorMessage
        result.costUSD = output.costUSD
        result.inputTokens = output.inputTokens
        result.outputTokens = output.outputTokens
        result.modelID = output.modelID
        result.inputVersionHash = inputHash
        result.configFingerprint = step.configurationFingerprint
        result.progressLabel = nil

        if let cost = output.costUSD {
          let charge = GenerationCharge(
            sessionID: run.draftID,
            itemID: result.id,
            modelID: output.modelID ?? step.modelRef?.modelID ?? step.kind.rawValue,
            kind: step.kind.rawValue
          )
          charge.costUSD = cost
          charge.inputTokens = output.inputTokens
          charge.outputTokens = output.outputTokens
          charge.costSource = "workflow"
          context.insert(charge)
        }

        if output.state == .interrupted || output.state == .needsVerification || output.state == .failed {
          result.state = output.state
          if let branch = step.branchPlatform { blockedBranches.insert(branch) } else { sharedBlocked = true }
        } else if output.state == .needsReview || step.requiresReview || step.kind == .review {
          result.state = .needsReview
          if let branch = step.branchPlatform { blockedBranches.insert(branch) } else { sharedBlocked = true }
        } else {
          result.state = .completed
          result.completedAt = .now
        }

        try? context.save()
      } catch let fsError as FilmStudioError {
        switch fsError {
        case .cloudTimeout(let filmID, let itemID, let jobID):
          result.externalFilmID = filmID
          result.externalItemID = itemID
          result.externalJobID = jobID
          result.state = .interrupted
          result.errorMessage = fsError.localizedDescription
        case .localRenderInterrupted(let filmID, let itemID, _):
          result.externalFilmID = filmID
          result.externalItemID = itemID
          result.generationLocationRaw = MediaGenerationLocation.local.rawValue
          result.state = .interrupted
          result.errorMessage = fsError.localizedDescription
        default:
          result.state = .failed
          result.errorMessage = fsError.localizedDescription
        }
        if let branch = step.branchPlatform { blockedBranches.insert(branch) } else { sharedBlocked = true }
        try? context.save()
      } catch {
        result.state = .failed
        result.errorMessage = error.localizedDescription
        if let branch = step.branchPlatform { blockedBranches.insert(branch) } else { sharedBlocked = true }
        try? context.save()
      }
    }

    // Update overall run status
    let states = run.stepResults.map(\.state)
    if isPaused {
      run.status = .paused
    } else if states.contains(.interrupted) || states.contains(.needsVerification) {
      run.status = .interrupted
    } else if states.contains(.needsReview) {
      run.status = .needsReview
    } else if states.contains(.failed) {
      run.status = .failed
    } else if states.allSatisfy({ $0 == .completed || $0 == .skipped }) {
      run.status = .completed
      run.completedAt = .now
    }
    run.updatedAt = .now

    // Materialize/update PlatformComposition records for ready branches (never auto-publishing).
    let compositions = materializeCompositions(for: run, originalText: originalText)
    try? context.save()
    return compositions
  }

  /// Approves a step currently paused in `.needsReview` and marks it `.completed`.
  func approveReviewStep(in run: WorkflowRun, stepID: UUID, markup: String? = nil) {
    guard let result = run.result(for: stepID), result.state == .needsReview else { return }
    if let markup, let original = result.correctionMarkup {
      guard GrammarMarkup.originalText(GrammarMarkup.parse(markup)) == GrammarMarkup.originalText(GrammarMarkup.parse(original)) else { return }
      result.correctionMarkup = markup
      result.outputText = GrammarMarkup.plainText(markup)
      for ref in fetchReferences(for: run.id) where ref.stepID == stepID && ref.status == .conflicting {
        if !result.outputText.contains(ref.claimText) { ref.isResolved = true }
      }
    }
    result.state = .completed
    result.completedAt = .now
    run.updatedAt = .now
    try? context.save()
  }

  /// Checks status / resumes an interrupted step (e.g., Film Studio cloud video job) without starting a duplicate job.
  func checkAndResumeInterruptedStep(
    in run: WorkflowRun,
    stepID: UUID,
    originalText: String
  ) async throws {
    guard let step = run.frozenSteps.first(where: { $0.id == stepID }),
          let result = run.result(for: stepID) else { return }
    let input = StepExecutionInput(
      runID: run.id,
      draftID: run.draftID,
      originalText: originalText,
      upstreamText: result.outputText.isEmpty ? originalText : result.outputText,
      step: step,
      upstreamReferences: [],
      upstreamMediaIDs: result.outputMediaAssetIDs,
      existingFilmID: result.externalFilmID,
      existingItemID: result.externalItemID,
      existingJobID: result.externalJobID
    )
    let output = try await executor.resumeOrVerify(input)
    var mediaIDs = result.outputMediaAssetIDs
    for payload in output.mediaAssets {
      if let asset = try persistMediaAsset(payload, draftID: run.draftID, runID: run.id) {
        mediaIDs.append(asset.id)
      }
    }
    result.outputMediaAssetIDs = mediaIDs
    result.state = output.state
    result.errorMessage = output.errorMessage
    if output.state == .completed { result.completedAt = .now }
    run.updatedAt = .now
    try? context.save()
  }

  /// Explicitly restarts a local render that was interrupted (never called automatically).
  func restartInterruptedLocalStep(
    in run: WorkflowRun,
    stepID: UUID,
    originalText: String
  ) async throws {
    guard let result = run.result(for: stepID) else { return }
    result.externalJobID = nil
    result.state = .waiting
    result.errorMessage = nil
    try? context.save()
    _ = try await execute(run: run, originalText: originalText, storageHealth: .persistent)
  }

  private func materializeCompositions(for run: WorkflowRun, originalText: String) -> [PlatformComposition] {
    let platforms = run.enabledPlatforms.isEmpty
      ? Array(Set(run.frozenSteps.compactMap(\.branchPlatform)))
      : run.enabledPlatforms
    let refs = fetchReferences(for: run.id)

    let existingComps = ((try? context.fetch(FetchDescriptor<PlatformComposition>())) ?? [])
      .filter { $0.runID == run.id }

    var output: [PlatformComposition] = []
    for platform in platforms {
      let unresolvedCount = run.warningCount(for: platform, references: refs)
      let branchSteps = run.frozenSteps.filter { $0.branchPlatform == platform }.sorted { $0.orderIndex < $1.orderIndex }
      let branchResults = branchSteps.compactMap { run.result(for: $0.id) }
      let sharedResults = run.frozenSteps.filter { $0.branchPlatform == nil }.sorted { $0.orderIndex < $1.orderIndex }.compactMap { run.result(for: $0.id) }

      let latestText = branchResults.last(where: { !$0.outputText.isEmpty })?.outputText
        ?? sharedResults.last(where: { !$0.outputText.isEmpty })?.outputText
        ?? originalText
      let mediaIDs = Array(Set(branchResults.flatMap(\.outputMediaAssetIDs) + sharedResults.flatMap(\.outputMediaAssetIDs)))

      let lang = branchSteps.last(where: { $0.targetLanguageCode != nil })?.targetLanguageCode
        ?? run.frozenSteps.last(where: { $0.branchPlatform == nil && $0.targetLanguageCode != nil })?.targetLanguageCode
        ?? "en"
      let timing = WorkflowGraphValidator.translationTiming(for: platform, in: run.frozenSteps)

      if let existing = existingComps.first(where: { $0.platform == platform }) {
        if !existing.isLockedAfterPublish {
          existing.caption = latestText
          if existing.mediaAssetIDs.isEmpty { existing.mediaAssetIDs = mediaIDs }
          existing.unresolvedClaimCount = unresolvedCount
          existing.languageCode = lang
          existing.translationTimingRaw = timing.rawValue
          existing.updatedAt = .now
        }
        output.append(existing)
      } else {
        let comp = PlatformComposition(
          draftID: run.draftID,
          runID: run.id,
          platform: platform,
          title: platform == .youtube ? String(latestText.prefix(70)) : "",
          caption: latestText,
          descriptionText: platform == .youtube ? latestText : "",
          languageCode: lang,
          translationTimingRaw: timing.rawValue
        )
        // One output per branch. Preserve any Composer override on subsequent runs.
        comp.accountID = branchSteps.last(where: { $0.preferredAccountID != nil })?.preferredAccountID
        comp.mediaAssetIDs = mediaIDs
        comp.unresolvedClaimCount = unresolvedCount
        context.insert(comp)
        output.append(comp)
      }
    }
    return output
  }

  private func persistMediaAsset(_ payload: GeneratedMediaPayload, draftID: UUID, runID: UUID) throws -> MediaAsset? {
    let stored: (relativePath: String, fileSize: Int64)
    if let sourceURL = payload.sourceURL, FileManager.default.fileExists(atPath: sourceURL.path) {
      stored = try ManagedMediaStore.importFile(from: sourceURL, suggestedName: payload.title, into: mediaDirectory)
    } else if let data = payload.rawData {
      stored = try ManagedMediaStore.storeData(data, filenameBase: payload.title, fileExtension: payload.fileExtension, into: mediaDirectory)
    } else {
      return nil
    }
    let asset = MediaAsset(
      draftID: draftID,
      runID: runID,
      kind: payload.kind,
      title: payload.title,
      relativeFilePath: stored.relativePath,
      mimeType: payload.mimeType,
      source: payload.source,
      durationSeconds: payload.durationSeconds,
      fileSizeBytes: stored.fileSize,
      filmStudioDocumentID: payload.filmStudioDocumentID,
      filmStudioAssetID: payload.filmStudioAssetID
    )
    context.insert(asset)
    return asset
  }

  private func fetchReferences(for runID: UUID) -> [ResearchReference] {
    let all = (try? context.fetch(FetchDescriptor<ResearchReference>())) ?? []
    return all.filter { $0.runID == runID }
  }

  static func hashInputs(text: String, mediaIDs: [UUID], stepConfig: String) -> String {
    let raw = [text, mediaIDs.map(\.uuidString).joined(separator: ","), stepConfig].joined(separator: "|")
    let digest = SHA256.hash(data: Data(raw.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }
}

/// Live step executor backed by FineText's existing providers, presets, local translation/humanizer, and Film Studio MCP client.
final class LiveWorkflowStepExecutor: WorkflowStepExecutor {
  let filmStudio: FilmStudioClient
  let evidence: EvidenceClient
  let textGenerator: @Sendable (_ prompt: String, _ modelRef: ModelRef?) async throws -> (text: String, modelID: String?, costUSD: Double?)
  let imageGenerator: @Sendable (_ prompt: String, _ aspectRatio: String, _ modelRef: ModelRef?) async throws -> Data?

  init(
    filmStudio: FilmStudioClient = FilmStudioClient(),
    evidence: EvidenceClient = .live(key: { "" }),
    textGenerator: @escaping @Sendable (_ prompt: String, _ modelRef: ModelRef?) async throws -> (text: String, modelID: String?, costUSD: Double?),
    imageGenerator: @escaping @Sendable (_ prompt: String, _ aspectRatio: String, _ modelRef: ModelRef?) async throws -> Data?
  ) {
    self.filmStudio = filmStudio
    self.evidence = evidence
    self.textGenerator = textGenerator
    self.imageGenerator = imageGenerator
  }

  func execute(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
    let step = input.step
    switch step.kind {
    case .originalText, .splitByPlatform:
      return StepExecutionOutput(state: .completed, text: input.upstreamText)

    case .findReferences, .factCheck, .webCheck, .newsCheck, .sourcePageCheck, .referenceCheck, .grammarFix:
      var modelID = step.modelRef?.modelID
      var cost: Double?
      let (markup, refs) = try await ResearchService.check(input, client: evidence) { prompt in
        let generated = try await self.textGenerator(prompt, step.modelRef)
        if let amount = generated.costUSD { cost = (cost ?? 0) + amount }
        modelID = generated.modelID ?? modelID
        guard !generated.text.trimmed.isEmpty else { throw CheckError("Choose an available text model to run this check.") }
        return generated.text
      }
      let changes = !GrammarMarkup.fixes(in: markup).isEmpty
      let unresolved = [.webCheck, .sourcePageCheck, .referenceCheck, .newsCheck].contains(step.kind)
        && refs.contains { $0.status.isWarning }
      return StepExecutionOutput(state: changes || unresolved ? .needsReview : .completed, text: input.upstreamText,
                                 correctionMarkup: markup, references: refs, costUSD: cost, modelID: modelID)

    case .translate:
      let targetLang = Language.named(code: step.targetLanguageCode ?? "ja")
      let prompt = """
      Translate the following text into \(targetLang.name) (\(targetLang.code)).
      \(step.instructions)
      Preserve facts, meaning, links, and hashtags. Return only the translation.

      \(input.upstreamText)
      """
      if let output = try await textOutput(prompt, model: step.modelRef) { return output }
      // Graceful offline fallback so flows remain demonstrable even with no provider configured yet
      return StepExecutionOutput(
        state: .completed,
        text: "[\(targetLang.code.uppercased())] \(input.upstreamText)",
        modelID: "local-fallback"
      )

    case .rewrite, .generateNarrative:
      let platformLabel = step.branchPlatform?.displayName ?? "general publishing"
      let tone = Tone(rawValue: step.toneRaw ?? "") ?? .natural
      let prompt = """
      \(step.kind == .generateNarrative ? "Write a short spoken narrative script" : "Rewrite the text") for \(platformLabel).
      Tone: \(tone.rawValue) — \(tone.guidance).
      Instructions: \(step.instructions)
      Preserve all factual claims accurately. Return only the finished text.

      \(input.upstreamText)
      """
      if let output = try await textOutput(prompt, model: step.modelRef) { return output }
      let fallback = Self.offlineRewrite(input.upstreamText, platform: step.branchPlatform, isNarrative: step.kind == .generateNarrative)
      return StepExecutionOutput(state: .completed, text: fallback, modelID: "local-fallback")

    case .humanize:
      let prompt = """
      Refine the wording so it reads naturally and conversationally, preserving all facts and links.
      \(step.instructions)

      \(input.upstreamText)
      """
      if let output = try await textOutput(prompt, model: step.modelRef) { return output }
      return StepExecutionOutput(state: .completed, text: input.upstreamText, modelID: "local-fallback")

    case .generateImage:
      let data: Data?
      do {
        data = try await imageGenerator("\(step.instructions)\n\n\(input.upstreamText)", step.aspectRatio ?? "16:9", step.modelRef)
      } catch {
        if step.modelRef != nil || error is CancellationError { throw error }
        data = nil
      }
      if let data, !data.isEmpty {
        return StepExecutionOutput(
          state: .completed,
          text: input.upstreamText,
          mediaAssets: [
            GeneratedMediaPayload(
              kind: .image,
              title: "\(step.branchPlatform?.displayName ?? "Shared") Hero",
              sourceURL: nil,
              rawData: data,
              fileExtension: "png",
              mimeType: "image/png",
              source: .fineTextImage,
              durationSeconds: nil,
              filmStudioDocumentID: nil,
              filmStudioAssetID: nil
            )
          ],
          modelID: step.modelRef?.modelID
        )
      }
      if step.modelRef != nil { throw APIError.empty }
      if filmStudio.isInstalled, let films = try? await filmStudio.discoverFilms(), let film = films.first {
        let resp = try await filmStudio.generateImage(filmID: film.id, prompt: step.instructions.isEmpty ? input.upstreamText : step.instructions, aspectRatio: step.aspectRatio ?? "16:9")
        return StepExecutionOutput(
          state: .completed,
          text: input.upstreamText,
          mediaAssets: resp.localFileURL.map {
            [GeneratedMediaPayload(
              kind: .image,
              title: step.title,
              sourceURL: $0,
              rawData: nil,
              fileExtension: $0.pathExtension.isEmpty ? "png" : $0.pathExtension,
              mimeType: "image/png",
              source: .filmStudio,
              durationSeconds: nil,
              filmStudioDocumentID: resp.filmID,
              filmStudioAssetID: resp.itemID
            )]
          } ?? [],
          externalFilmID: resp.filmID,
          externalItemID: resp.itemID
        )
      }
      return StepExecutionOutput(state: .completed, text: input.upstreamText)

    case .generateVideo:
      guard filmStudio.isInstalled else {
        throw FilmStudioError.notInstalled
      }
      let filmID = try await resolveFilmID(existing: input.existingFilmID)
      let duration = step.durationSeconds ?? 10
      let aspect = step.aspectRatio ?? "16:9"
      var prompt = step.instructions.isEmpty ? input.upstreamText : step.instructions
      var preparation: StepExecutionOutput?
      if let model = step.modelRef {
        let request = """
        Write a single production-ready video prompt for a \(duration)-second \(aspect) clip for \(step.branchPlatform?.displayName ?? "general publishing").
        Describe the subject, action, framing, camera movement and timing. Preserve the facts in the draft.
        Return only the prompt, without commentary or markdown.
        Creative instructions: \(step.instructions)

        Draft:
        \(input.upstreamText)
        """
        preparation = try await textOutput(request, model: model)
        guard let prepared = preparation?.text else { throw APIError.empty }
        prompt = prepared
      }
      try Task.checkCancellation()
      let resp = try await filmStudio.generateVideo(
        filmID: filmID,
        prompt: prompt,
        durationSeconds: duration,
        aspectRatio: aspect,
        location: step.generationLocation
      )
      var output = mapFilmResponse(resp, kind: .video, title: step.title, text: input.upstreamText)
      output.modelID = preparation?.modelID
      output.costUSD = preparation?.costUSD
      return output

    case .generateNarration:
      guard filmStudio.isInstalled else { throw FilmStudioError.notInstalled }
      let filmID = try await resolveFilmID(existing: input.existingFilmID)
      let resp = try await filmStudio.generateNarration(filmID: filmID, script: input.upstreamText)
      return mapFilmResponse(resp, kind: .narration, title: step.title, text: input.upstreamText)

    case .generateMusic:
      guard filmStudio.isInstalled else { throw FilmStudioError.notInstalled }
      let filmID = try await resolveFilmID(existing: input.existingFilmID)
      let resp = try await filmStudio.generateMusic(
        filmID: filmID,
        prompt: step.instructions.isEmpty ? "Warm modern ambient underscore" : step.instructions,
        durationSeconds: step.durationSeconds ?? 15
      )
      return mapFilmResponse(resp, kind: .music, title: step.title, text: input.upstreamText)

    case .generateAudio:
      throw FilmStudioError.unsupportedGenerator("audio_generate")

    case .compose, .review:
      return StepExecutionOutput(state: step.kind == .review ? .needsReview : .completed, text: input.upstreamText)
    }
  }

  /// Only Automatic can substitute an offline result for a failed request.
  private func textOutput(_ prompt: String, model: ModelRef?) async throws -> StepExecutionOutput? {
    do {
      let generated = try await textGenerator(prompt, model)
      let text = Prompts.clean(generated.text)
      guard !text.trimmed.isEmpty else { throw APIError.empty }
      return StepExecutionOutput(text: text, costUSD: generated.costUSD, modelID: generated.modelID ?? model?.modelID)
    } catch {
      if model != nil || error is CancellationError { throw error }
      return nil
    }
  }

  func resumeOrVerify(_ input: StepExecutionInput) async throws -> StepExecutionOutput {
    guard let filmID = input.existingFilmID,
          let itemID = input.existingItemID,
          let jobID = input.existingJobID else {
      return try await execute(input)
    }
    let resp = try await filmStudio.checkAndResumeVideoJob(filmID: filmID, itemID: itemID, jobID: jobID)
    return mapFilmResponse(resp, kind: .video, title: input.step.title, text: input.upstreamText)
  }

  private func resolveFilmID(existing: String?) async throws -> String {
    if let existing, !existing.isEmpty { return existing }
    let films = try await filmStudio.discoverFilms()
    return films.first?.id ?? "default-film"
  }

  private func mapFilmResponse(_ resp: FilmStudioMediaResponse, kind: MediaAssetKind, title: String, text: String) -> StepExecutionOutput {
    let assets: [GeneratedMediaPayload] = resp.localFileURL.map { url in
      [GeneratedMediaPayload(
        kind: kind,
        title: title,
        sourceURL: url,
        rawData: nil,
        fileExtension: url.pathExtension.isEmpty ? (kind.isVideoCompatible ? "mp4" : "wav") : url.pathExtension,
        mimeType: kind.isVideoCompatible ? "video/mp4" : "audio/wav",
        source: .filmStudio,
        durationSeconds: resp.durationSeconds,
        filmStudioDocumentID: resp.filmID,
        filmStudioAssetID: resp.itemID
      )]
    } ?? []
    let mappedState: StepExecutionState = switch resp.status {
    case .completed: .completed
    case .interruptedResumable, .interruptedRestartRequired: .interrupted
    case .running, .queued: .needsVerification
    case .failed: .failed
    }
    return StepExecutionOutput(
      state: mappedState,
      text: text,
      mediaAssets: assets,
      externalFilmID: resp.filmID,
      externalItemID: resp.itemID,
      externalJobID: resp.jobID,
      errorMessage: resp.message
    )
  }

  private static func offlineRewrite(_ text: String, platform: PublishingPlatform?, isNarrative: Bool) -> String {
    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if isNarrative {
      return "Script (10s): \(cleaned)"
    }
    switch platform {
    case .x:
      return String(cleaned.prefix(260))
    case .linkedin:
      return "\(cleaned)\n\nBuilt for teams shipping across platforms without repeating work."
    case .threads:
      return "\(cleaned) — curious how your team handles multi-platform launches?"
    case .instagram:
      return "\(cleaned)\n\n#FineText #ContentCreation"
    case .youtube:
      return "\(cleaned)\n\nWatch the full walkthrough in this release video."
    case .tiktok:
      return "\(cleaned) #FineText #CreatorWorkflow"
    case .facebook, .none:
      return cleaned
    }
  }
}
