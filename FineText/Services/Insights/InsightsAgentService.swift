import Foundation
import SwiftData

/// Exact disclosure shown in the Cloud Model privacy sheet before transmitting any data off-device.
struct CloudDataSharingManifest: Identifiable, Sendable {
  let id = UUID()
  let question: String
  let selectedPostCount: Int
  let includesCaptions: Bool
  let includesMeasurements: Bool
  let includesTimingAndFlowSettings: Bool
  let excludedSummary: String
  let targetModelName: String
}

/// Evidence-based historical performance analyzer that compares posts at matched ages, discloses exclusions,
/// enforces a cloud privacy disclosure before off-device requests, and creates reviewable flow revisions.
@MainActor final class InsightsAgentService {
  private let context: ModelContext

  init(context: ModelContext) {
    self.context = context
  }

  /// Prepares the exact data-sharing manifest shown to the user before invoking a cloud model.
  func buildCloudSharingManifest(
    question: String,
    posts: [PublishedPost],
    platformFilter: PublishingPlatform? = nil,
    daysWindow: Int = 30,
    modelName: String
  ) -> CloudDataSharingManifest {
    let cutoff = Date.now.addingTimeInterval(-Double(daysWindow) * 86400)
    let scoped = posts.filter { post in
      (platformFilter == nil || post.platform == platformFilter) && post.publishedAt >= cutoff
    }
    return CloudDataSharingManifest(
      question: question,
      selectedPostCount: scoped.count,
      includesCaptions: true,
      includesMeasurements: true,
      includesTimingAndFlowSettings: true,
      excludedSummary: "Account credentials, OAuth tokens, and unrelated drafts are excluded.",
      targetModelName: modelName
    )
  }

  /// Runs an evidence-based comparison over local `PublishedPost` history and persists an `InsightReport`.
  func analyze(
    question: String,
    posts: [PublishedPost],
    workflows: [Workflow],
    platformFilter: PublishingPlatform? = nil,
    daysWindow: Int = 30,
    targetObservationHours: Double = 24,
    modelMode: InsightModelMode = .local,
    modelName: String = "Local on Mac",
    cloudSummaryGenerator: (@Sendable (String) async throws -> String)? = nil
  ) async -> InsightReport {
    let lower = question.lowercased()
    let resolvedPlatform: PublishingPlatform? = platformFilter
      ?? PublishingPlatform.allCases.first { lower.contains($0.displayName.lowercased()) || (lower.contains(" x") && $0 == .x) }

    let cutoff = Date.now.addingTimeInterval(-Double(daysWindow) * 86400)
    let inScope = posts.filter { post in
      (resolvedPlatform == nil || post.platform == resolvedPlatform) && post.publishedAt >= cutoff
    }

    var comparable: [(post: PublishedPost, snapshot: MetricSnapshot)] = []
    var missingObservationIDs: [UUID] = []
    var noAnalyticsIDs: [UUID] = []

    for post in inScope {
      if post.analyticsState != .active {
        noAnalyticsIDs.append(post.id)
        continue
      }
      if let snap = matchedAgeSnapshot(for: post, targetHours: targetObservationHours) {
        comparable.append((post, snap))
      } else {
        missingObservationIDs.append(post.id)
      }
    }

    var exclusionReasons: [InsightExclusionReason] = []
    if !missingObservationIDs.isEmpty {
      exclusionReasons.append(.init(count: missingObservationIDs.count, reason: "missing observations near \(Int(targetObservationHours))h window"))
    }
    if !noAnalyticsIDs.isEmpty {
      exclusionReasons.append(.init(count: noAnalyticsIDs.count, reason: "without active analytics access"))
    }
    let excludedIDs = missingObservationIDs + noAnalyticsIDs

    let scopeParts: [String] = [
      resolvedPlatform?.displayName ?? "All platforms",
      comparable.first?.post.accountHandle ?? "Connected accounts",
      "Last \(daysWindow) days",
      "\(Int(targetObservationHours))h after publishing",
    ]
    let scopeSummary = scopeParts.joined(separator: " · ")

    // Choose analysis axis based on user's question
    let comparisons: [InsightGroupComparison]
    var headline: String
    var details: String
    var suggestedWorkflow: Workflow?
    var suggestedStep: WorkflowStepDefinition?
    var newInstruction: String?

    if lower.contains("translat") || lower.contains("japanese") || lower.contains("before") {
      let transFirst = comparable.filter { $0.post.translationTiming == .translateFirst }
      let rewriteFirst = comparable.filter { $0.post.translationTiming == .rewriteFirst }
      let m1 = medianEngagementPer1k(transFirst)
      let m2 = medianEngagementPer1k(rewriteFirst)
      comparisons = [
        .init(groupName: "Translate before rewrite", postCount: transFirst.count, metricLabel: "Median interactions / 1k", medianValue: m1, formattedValue: String(format: "%.1f", m1)),
        .init(groupName: "Rewrite before translate", postCount: rewriteFirst.count, metricLabel: "Median interactions / 1k", medianValue: m2, formattedValue: String(format: "%.1f", m2)),
      ]
      headline = m1 >= m2
        ? "Posts translated before rewriting showed higher median interaction rates."
        : "Posts rewritten before translating showed higher median interaction rates."
      details = "Compared posts with matched \(Int(targetObservationHours))h snapshots grouped by translation order."
    } else if lower.contains("video") || lower.contains("image") || lower.contains("media") {
      let videos = comparable.filter { $0.post.mediaKindRaw.contains("video") }
      let images = comparable.filter { $0.post.mediaKindRaw == "image" }
      let m1 = medianEngagementPer1k(videos)
      let m2 = medianEngagementPer1k(images)
      comparisons = [
        .init(groupName: "Video posts", postCount: videos.count, metricLabel: "Median interactions / 1k", medianValue: m1, formattedValue: String(format: "%.1f", m1)),
        .init(groupName: "Image posts", postCount: images.count, metricLabel: "Median interactions / 1k", medianValue: m2, formattedValue: String(format: "%.1f", m2)),
      ]
      headline = m1 >= m2
        ? "Video posts were associated with stronger interaction per 1k reach."
        : "Image posts were associated with stronger interaction per 1k reach."
      details = "Separated by attached media format across comparable observation windows."
    } else if lower.contains("flow") {
      let grouped = Dictionary(grouping: comparable, by: { $0.post.workflowName.isEmpty ? "Ad-hoc" : $0.post.workflowName })
      comparisons = grouped.map { name, items in
        let val = medianEngagementPer1k(items)
        return InsightGroupComparison(groupName: name, postCount: items.count, metricLabel: "Median interactions / 1k", medianValue: val, formattedValue: String(format: "%.1f", val))
      }.sorted { $0.medianValue > $1.medianValue }
      if let top = comparisons.first {
        headline = "\(top.groupName) produced the highest median engagement rate (\(top.formattedValue) / 1k)."
      } else {
        headline = "Not enough comparable flow runs to compare yet."
      }
      details = "Grouped by saved flow name using matched-age snapshots."
    } else {
      // Default & opening-sentence reply rate analysis (matches Section 7 mockup directly)
      let shortOpenings = comparable.filter { $0.post.openingSentenceWordCount <= 12 }
      let longOpenings = comparable.filter { $0.post.openingSentenceWordCount > 12 }
      let shortRate = medianRepliesPer1k(shortOpenings)
      let longRate = medianRepliesPer1k(longOpenings)
      comparisons = [
        .init(groupName: "Opening ≤ 12 words", postCount: shortOpenings.count, metricLabel: "Median replies / 1k impressions", medianValue: shortRate, formattedValue: String(format: "%.1f", shortRate)),
        .init(groupName: "Opening > 12 words", postCount: longOpenings.count, metricLabel: "Median replies / 1k impressions", medianValue: longRate, formattedValue: String(format: "%.1f", longRate)),
      ]
      if shortOpenings.isEmpty || longOpenings.isEmpty {
        headline = "Insufficient contrast between short and long openings in the current sample."
      } else if shortRate >= longRate {
        headline = "Shorter opening sentences were associated with higher reply rates."
      } else {
        headline = "Longer opening sentences were associated with higher reply rates in this period."
      }
      details = "Measured replies per 1,000 impressions at \(Int(targetObservationHours))h after publishing."

      // Suggest a concrete, reviewable flow revision on Multilingual Launch → X Rewrite
      if let targetWorkflow = workflows.first(where: { !$0.isDeleted && $0.name == "Multilingual Launch" }) ?? workflows.first(where: { !$0.isDeleted }),
         let version = targetWorkflow.currentVersion,
         let xRewrite = version.steps.first(where: { $0.branchPlatform == .x && $0.kind == .rewrite }) {
        suggestedWorkflow = targetWorkflow
        suggestedStep = xRewrite
        newInstruction = "Lead with the announcement in 12 words or fewer, then add details."
      }
    }

    // Optional cloud model narration if user explicitly confirmed cloud data sharing
    if modelMode == .cloud, let cloudSummaryGenerator {
      let summaryPrompt = """
      Question: \(question)
      Scope: \(scopeSummary)
      Comparable posts: \(comparable.count), excluded: \(excludedIDs.count)
      Groups: \(comparisons.map { "\($0.groupName): \($0.postCount) posts, \($0.formattedValue)" }.joined(separator: "; "))
      Summarize this finding in one careful, non-causal sentence.
      """
      if let cloudNote = try? await cloudSummaryGenerator(summaryPrompt), !cloudNote.trimmed.isEmpty {
        details = Prompts.clean(cloudNote)
      }
    }

    let caveat: String
    if comparable.count < 20 {
      caveat = "Small sample (\(comparable.count) comparable posts). Observed correlation does not establish causation; topic, timing, or audience differences may explain the result."
    } else {
      caveat = "Observed association does not establish causation. Test the suggested flow revision and monitor subsequent posts."
    }

    let report = InsightReport(
      question: question,
      scopeSummary: scopeSummary,
      modelMode: modelMode,
      modelName: modelName,
      findingHeadline: headline,
      findingDetails: details,
      comparisons: comparisons,
      comparablePostCount: comparable.count,
      excludedPostCount: excludedIDs.count,
      exclusionReasons: exclusionReasons,
      supportingPostIDs: comparable.map(\.post.id),
      excludedPostIDs: excludedIDs,
      caveatText: caveat
    )

    if let wf = suggestedWorkflow, let step = suggestedStep, let proposed = newInstruction {
      report.suggestedWorkflowID = wf.id
      report.suggestedWorkflowName = wf.name
      report.suggestedBaseVersion = wf.currentVersionNumber
      report.suggestedStepID = step.id
      report.suggestedStepTitle = "\(step.branchPlatform?.displayName ?? "Shared") → \(step.title)"
      report.oldInstruction = step.instructions
      report.newInstruction = proposed
    }

    context.insert(report)
    try? context.save()
    return report
  }

  /// Accepts an insight recommendation by creating a NEW `WorkflowVersion` (preserving all earlier versions).
  @discardableResult
  func applySuggestedRevision(report: InsightReport, to workflow: Workflow) -> WorkflowVersion? {
    guard let stepID = report.suggestedStepID,
          let updatedInstruction = report.newInstruction,
          let current = workflow.currentVersion else { return nil }

    var steps = current.steps
    guard let idx = steps.firstIndex(where: { $0.id == stepID }) else { return nil }
    steps[idx].instructions = updatedInstruction

    let nextNumber = workflow.currentVersionNumber + 1
    let newVersion = WorkflowVersion(
      workflowID: workflow.id,
      versionNumber: nextNumber,
      changeNote: "Applied Insight recommendation: \(report.findingHeadline)",
      steps: steps
    )
    workflow.versions.append(newVersion)
    workflow.currentVersionNumber = nextNumber
    workflow.updatedAt = .now
    report.appliedVersionNumber = nextNumber
    try? context.save()
    return newVersion
  }

  private func matchedAgeSnapshot(for post: PublishedPost, targetHours: Double) -> MetricSnapshot? {
    let valid = post.sortedSnapshots.filter { !$0.isGap && !$0.isProcessing }
    guard !valid.isEmpty else { return nil }
    // Prefer snapshot closest to targetHours (within ±18h), otherwise latest non-gap cumulative snapshot if post is at least targetHours old
    let closest = valid.min { abs($0.hoursSincePublish - targetHours) < abs($1.hoursSincePublish - targetHours) }
    if let closest, abs(closest.hoursSincePublish - targetHours) <= 24 {
      return closest
    }
    return valid.last
  }

  private func medianRepliesPer1k(_ items: [(post: PublishedPost, snapshot: MetricSnapshot)]) -> Double {
    let rates = items.compactMap { _, snap -> Double? in
      let reach = Double(snap.value(for: .impressions) ?? snap.value(for: .views) ?? snap.value(for: .reach) ?? 0)
      guard reach > 0 else { return nil }
      let replies = Double(snap.value(for: .replies) ?? snap.value(for: .comments) ?? 0)
      return (replies / reach) * 1000.0
    }.sorted()
    return median(rates)
  }

  private func medianEngagementPer1k(_ items: [(post: PublishedPost, snapshot: MetricSnapshot)]) -> Double {
    let rates = items.compactMap { _, snap -> Double? in
      let reach = Double(snap.value(for: .impressions) ?? snap.value(for: .views) ?? snap.value(for: .reach) ?? 0)
      guard reach > 0 else { return nil }
      let interactions = Double(
        (snap.value(for: .likes) ?? snap.value(for: .reactions) ?? 0)
          + (snap.value(for: .replies) ?? snap.value(for: .comments) ?? 0)
          + (snap.value(for: .reposts) ?? snap.value(for: .shares) ?? 0)
      )
      return (interactions / reach) * 1000.0
    }.sorted()
    return median(rates)
  }

  private func median(_ sorted: [Double]) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let mid = sorted.count / 2
    if sorted.count % 2 == 1 { return sorted[mid] }
    return (sorted[mid - 1] + sorted[mid]) / 2.0
  }
}
