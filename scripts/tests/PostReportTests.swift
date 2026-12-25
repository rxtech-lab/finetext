import Foundation
import SwiftData

extension StudioWorkflowTests {
  @MainActor static func verifyPostReports(posts: [PublishedPost], in context: ModelContext) async throws {
    let data = InsightDataset(posts)
    let post = posts.first { $0.title == "Reusable multilingual flows" }!
    let facts = PostReportFacts(postID: post.id, data: data)!
    precondition(facts.values["latest.impressions"]?.numberValue == 7150)
    precondition(facts.values["trend.impressions"]?.arrayValue?.count == 6)
    precondition(facts.comparedPostIDs.count > 5 && !facts.comparedPostIDs.contains(post.id))
    precondition(facts.values["ranking.likes"]!.arrayValue!.contains { $0["label"]?.stringValue == "This post" })
    precondition(facts.values["latest.saves"] == nil, "An unavailable number must not look like zero")
    let unmeasured = posts.first { $0.title == "Quick release tip #1" }!
    precondition(PostReportFacts(postID: unmeasured.id, data: data) == nil)

    let demoReply = PostReportWriter.demoReply(names: Set(facts.values.keys))
    let content = try PostReportWriter.read("Here it is:\n```json\n\(demoReply)\n```", facts: facts)
    precondition(content.spec!.elements["seen"]?.props["value"]?.numberValue == 7150)
    precondition(content.spec!.elements["growth"]?.props["items"] == facts.values["trend.impressions"])
    precondition(content.problems.count == 2 && content.suggestions.map(\.target) == [.draft, .flow, .next])
    precondition(content.problems[0].evidence!.hasPrefix("Impressions: ") && content.problems[0].evidence!.contains("Your typical post: "))
    let words = #""problems":[{"title":"P","detail":"D"}],"suggestions":[{"target":"draft","title":"T","detail":"D"}]"#
    func reply(_ element: String, words: String = words) -> String {
      #"{"headline":"H","summary":"S",\#(words),"spec":{"root":"r","elements":{"r":{"type":"Stack","children":["a","c"]},"a":\#(element),"c":{"type":"LineChart","props":{"items":{"$data":"trend.likes"}}}}}}"#
    }
    _ = try PostReportWriter.read(reply(#"{"type":"Text","props":{"text":"Fine"}}"#), facts: facts)
    let text = #"{"type":"Text","props":{"text":"Fine"}}"#
    for bad in [
      "Sorry, no.",
      reply(text, words: #""problems":[],"suggestions":[{"target":"draft","title":"T","detail":"D"}]"#),
      reply(text, words: #""problems":[{"title":"P","detail":"D"}],"suggestions":[]"#),
      reply(text, words: #""problems":[{"title":"P","detail":"D","metric":"followers"}],"suggestions":[{"target":"draft","title":"T","detail":"D"}]"#),
      reply(text, words: #""problems":[{"title":"P","detail":"D"}],"suggestions":[{"target":"account","title":"T","detail":"D"}]"#),
      reply(#"{"type":"Stat","props":{"label":"Seen","value":9000}}"#),
      reply(#"{"type":"Stat","props":{"label":"Seen","value":{"$data":"latest.followers"}}}"#),
      reply(#"{"type":"Stat","props":{"label":"Seen","value":{"$data":"trend.likes"}}}"#),
      reply(#"{"type":"BarChart","props":{"items":[{"label":"X","value":1}]}}"#),
      reply(#"{"type":"Text","props":{"text":{"$data":"latest.likes"}}}"#),
      reply(#"{"type":"Image","props":{"url":"https://example.com/a.png"}}"#),
    ] {
      do {
        _ = try PostReportWriter.read(bad, facts: facts)
        preconditionFailure("Invalid report accepted: \(bad)")
      } catch { precondition(!error.localizedDescription.isEmpty) }
    }

    // Every prefix of a reply can be shown, only ever adds to what was there, and ends as the finished report.
    var drafts: [PostReportWriter.Content] = []
    for end in demoReply.indices {
      if let draft = PostReportWriter.draft(String(demoReply[...end]), facts: facts) { drafts.append(draft) }
      else { precondition(drafts.isEmpty, "A draft must not disappear") }
    }
    for (a, b) in zip(drafts, drafts.dropFirst()) {
      precondition(b.headline.hasPrefix(a.headline) && b.summary.hasPrefix(a.summary))
      precondition(Set(a.spec?.elements.keys.map(\.self) ?? []).isSubset(of: b.spec?.elements.keys.map(\.self) ?? []))
      precondition(b.problems.count >= a.problems.count && b.suggestions.count >= a.suggestions.count)
      try b.spec?.validate()
    }
    precondition(drafts.first!.headline == "Y" && drafts.last! == content)
    precondition(drafts.contains { ($0.spec?.elements.count ?? 0) > 2 && $0.spec!.elements.count < content.spec!.elements.count })
    precondition(PartialJSON.value(in: #"{"a":"x\u00"#)?["a"]?.stringValue == "x")
    precondition(PartialJSON.value(in: #"{"a":[1,{"b":"#)?["a"]?.arrayValue?.count == 2)
    precondition(PartialJSON.value(in: "Thinking") == nil)
    // A draft follows the same rules, and a loop in the tree can't hang it.
    let typed = PostReportWriter.draft(reply(#"{"type":"Stat","props":{"label":"Seen","value":9000}}"#), facts: facts)
    precondition(typed?.spec?.elements["a"] == nil && typed?.spec?.elements["c"] != nil)
    let looped = PostReportWriter.draft(#"{"headline":"H","spec":{"root":"r","elements":{"r":{"type":"Stack","children":["t","r"]},"t":{"type":"Text","props":{"text":"T"},"children":["r"]}}}}"#, facts: facts)
    precondition(looped?.spec?.elements["r"]?.children == ["t"])

    // A rejected reply is corrected once, and the saved report keeps its numbers.
    let store = PostReportStore()
    var prompts: [String] = []
    var streamed = false
    func run(_ posts: [PublishedPost], asked: Bool = true, _ generate: @escaping PostReportWriter.Generate) async -> PostReportStore.Outcome {
      await withCheckedContinuation { done in
        store.write(ReportSubject.refreshing(posts), among: { allPosts }, by: .init(name: "Test agent", isLocal: true, generate: generate), in: context, asked: asked) { done.resume(returning: $0) }
      }
    }
    let allPosts = posts
    let outcome = await run([post]) { prompt, onDelta in
      prompts.append(prompt)
      guard prompts.count > 1 else { return "nothing" }
      onDelta(demoReply)
      if case .writing(let draft?) = store.phase(.post(post.id)) { streamed = draft.spec == content.spec }
      return demoReply
    }
    precondition(outcome == .finished(count: 1) && prompts.count == 2 && prompts[1].contains("previous reply couldn't be used"))
    precondition(streamed && store.phase(.post(post.id)) == nil)
    precondition(prompts[0].contains(post.caption) && prompts[0].contains("FLOW: none"))

    // Refreshing many posts writes one report at a time and leaves out posts without numbers. A failure stops the rest.
    let others = posts.filter { $0.platform == .x && $0.latestSnapshot != nil && $0.id != post.id }.prefix(3)
    var running = 0
    let batch = await run([unmeasured] + others, asked: false) { _, _ in
      running += 1
      precondition(running == 1 && others.contains { store.phase(.post($0.id)) == .writing(nil) })
      try await Task.sleep(for: .milliseconds(5))
      running -= 1
      return demoReply
    }
    precondition(batch == .finished(count: 3))
    var calls = 0
    let failed = await run(Array(others), asked: false) { _, _ in
      calls += 1
      throw APIError.http(0, "Signed out")
    }
    precondition(failed == .failed(APIError.http(0, "Signed out").localizedDescription) && calls == 1 && others.allSatisfy { store.phase(.post($0.id)) == nil })
    // One unreadable report is asked for twice, then the others are still written.
    calls = 0
    let partly = await run(Array(others), asked: false) { _, _ in
      calls += 1
      return calls <= 2 ? "nothing" : demoReply
    }
    guard case .failed = partly else { preconditionFailure("A lost report must be mentioned") }
    precondition(calls == 4, "The other reports must still be written")
    let saved = try ModelContext(context.container).fetch(FetchDescriptor<InsightReport>()).first { $0.postID == post.id }!
    precondition(saved.modelName == "Test agent" && saved.dashboard?.spec == content.spec)
    precondition(saved.dashboard?.problems == content.problems && saved.dashboard?.suggestions == content.suggestions)

    // The report agent sees the author's best posts and the flow. The studio agent sees what it can change.
    let flow = Workflow(name: "Launch")
    let step = WorkflowStepDefinition(kind: .rewrite, title: "Rewrite for X", branchPlatform: .x, instructions: "Keep it short.")
    let other = WorkflowStepDefinition(kind: .rewrite, title: "Rewrite for LinkedIn", branchPlatform: .linkedin, instructions: "Be formal.")
    flow.versions = [WorkflowVersion(workflowID: flow.id, versionNumber: 1, changeNote: "", steps: [step, other])]
    let prompt = PostReportWriter.prompt(for: post, among: posts, flow: flow, facts: facts, language: "English")
    precondition(prompt.contains("Keep it short.") && !prompt.contains("Be formal."))
    let top = posts.first { $0.id == facts.comparedAudience.first?.id }!
    precondition(prompt.contains(top.caption.prefix(60)) && facts.comparedAudience.map(\.count) == facts.comparedAudience.map(\.count).sorted(by: >))
    let draftID = UUID()
    let summary = PostReportWriter.agentSummary(saved, of: post, draftID: draftID, flow: flow)
    precondition(JSONSerialization.isValidJSONObject(summary))
    precondition(summary["draft_id"] as? String == draftID.uuidString && summary["flow_id"] as? String == flow.id.uuidString)
    precondition((summary["suggestions"] as? [[String: String]])?.map { $0["applies_to"] } == ["draft", "flow", "next"])
    let gone = PostReportWriter.agentSummary(saved, of: post, draftID: nil, flow: nil)
    precondition(JSONSerialization.isValidJSONObject(gone) && gone["draft_id"] is NSNull && gone["flow_id"] is NSNull)
    // Reuse both report identities. A filtered comparison must never become a draft report.
    let video = posts.first { $0.platform == .youtube }!
    for item in [post, video, unmeasured] { item.draftID = draftID }
    let comparison = InsightReport(question: "Earlier comparison", scopeSummary: "", modelMode: .local, modelName: "A",
      findingHeadline: "Untouched", findingDetails: "", comparisons: [], comparablePostCount: 0, excludedPostCount: 0,
      exclusionReasons: [], supportingPostIDs: [], excludedPostIDs: [], caveatText: "")
    comparison.draftID = draftID
    context.insert(comparison)
    try context.save()
    let group = PostReportFacts(draftID: draftID, posts: posts)!
    precondition(Set(group.comparedPostIDs) == [post.id, video.id] && group.excludedPostIDs == [unmeasured.id])
    precondition(group.values["compare.likes"]?.arrayValue?.count == 2 && group.values["compare.views"] == nil)
    let key = group.draftRows.first { $0.id == post.id }!.key
    precondition(group.evidence("\(key).impressions")?.contains("X") == true)
    let subjects = ReportSubject.refreshing([post, video, post])
    precondition(subjects == [.post(post.id), .post(video.id), .draft(draftID)])
    let groupReply = PostReportWriter.demoDraftReply(names: Set(group.values.keys))
    let chartFirst = PostReportWriter.draft(#"{"spec":{"root":"a","elements":{"a":{"type":"Stat","props":{"value":{"$data":"latest.posts"}}}}}"#, facts: group)
    precondition(chartFirst?.spec?.elements["a"]?.props["value"]?.numberValue == 2)
    let first = await run([post]) { prompt, onDelta in
      if prompt.contains("Write one draft report") {
        precondition(prompt.contains(video.caption) && !prompt.contains(top.caption) && !prompt.contains("PRIOR REPORT:"))
        // The model sends the opening brace, a burst of Chinese text, then pauses before the headline.
        let prefix = #"{"summary":"开头很清晰","strengths":[{"title":"简洁","detail":"对比具体"#
        onDelta("{")
        onDelta(String(prefix.dropFirst()))
        try await Task.sleep(for: .milliseconds(180))
        guard case .writing(let partial?) = store.phase(.draft(draftID)) else { preconditionFailure("Lost a burst during the pause") }
        precondition(partial.headline.isEmpty && partial.summary == "开头很清晰" && partial.strengths.first?.detail == "对比具体")
        precondition(store.receivedCharacters == prefix.count)
        let notSaved = try ReportSubject.draft(draftID).saved(in: context)
        precondition(notSaved == nil)
        let rest = #""}],"headline":"First report","# + String(groupReply[groupReply.range(of: #""problems":"#)!.lowerBound...])
        onDelta(rest)
        return prefix + rest
      }
      precondition(prompt.contains("PRIOR REPORT:") && prompt.contains(content.headline))
      return demoReply
    }
    precondition(first == .finished(count: 2))
    let initial = try ReportSubject.draft(draftID).saved(in: context)!
    let groupID = initial.id, created = initial.createdAt
    precondition(initial.dashboard?.strengths?.isEmpty == false && initial.excludedPostIDs == [unmeasured.id])
    let original = post.latestSnapshot!.rawMetrics
    post.latestSnapshot!.rawMetrics["likes"] = 9876
    let second = await run([post]) { prompt, onDelta in
      precondition(prompt.contains("PRIOR REPORT:") && prompt.contains("9876"))
      if prompt.contains("Write one draft report") {
        let updatedReply = groupReply.replacingOccurrences(of: "The walkthrough", with: "Updated walkthrough")
        let split = updatedReply.range(of: #""suggestions":"#)!.lowerBound
        onDelta(String(updatedReply[..<split]))
        guard case .writing(let partial?) = store.phase(.draft(draftID)) else { preconditionFailure("No live update") }
        precondition(partial.spec != nil && partial.headline.hasPrefix("Updated") && partial.suggestions.isEmpty)
        precondition(initial.findingHeadline == "First report", "Do not persist partial revisions")
        onDelta(String(updatedReply[split...]))
        return updatedReply
      }
      return demoReply
    }
    precondition(second == .finished(count: 2))
    precondition(store.receivedCharacters == 0)
    let persisted = try ModelContext(context.container).fetch(FetchDescriptor<InsightReport>())
    let updated = persisted.filter { $0.subject == .draft(draftID) }
    precondition(updated.count == 1 && updated[0].id == groupID && updated[0].createdAt == created && updated[0].updatedAt != nil)
    precondition(updated[0].findingHeadline.hasPrefix("Updated walkthrough") && comparison.findingHeadline == "Untouched")
    let individual = persisted.filter { $0.postID == post.id }
    precondition(individual.count == 1 && individual[0].id == saved.id && individual[0].dashboard?.spec?.elements["likes"]?.props["value"]?.numberValue == 9876)
    let failedRevision = await run([post]) { _, _ in "invalid" }
    guard case .failed = failedRevision else { preconditionFailure("An invalid edit should fail") }
    precondition(initial.findingHeadline.hasPrefix("Updated walkthrough"))
    post.latestSnapshot!.rawMetrics = original
    for item in [post, video, unmeasured] { item.draftID = nil }
    try context.save()
    print("PASS: draft and individual reports edit in place, isolate evidence and survive invalid edits")

    // Reports from earlier versions have no visuals.
    let old = try JSONDecoder().decode(InsightDashboard.self, from: Data(#"{"title":"T","answer":"A"}"#.utf8))
    precondition(old.spec == nil && old.problems == nil && old.answer == "A")
    print("PASS: post reports explain problems and changes, reach the agent, stream, chart only measured numbers, retry once, queue after a refresh and are saved with their visuals")
  }

  @MainActor static func verifyTrackingStatus(in directory: URL) async throws {
    let store = StudioPersistence.makeContainer(url: directory.appending(path: "tracking-status.store")).container
    let context = store.mainContext
    let account = PublishingAccount(platform: .x, handle: "@demo", displayName: "Demo", isSimulated: true)
    let post = PublishedPost(platform: .x, accountID: account.id, accountHandle: "@demo", title: "Old", caption: "",
                             publishedURL: "https://x.com/demo/status/9", remotePostID: "9", publishedAt: .now.addingTimeInterval(-30 * 86400))
    context.insert(account)
    context.insert(post)
    let service = PerformanceTrackingService(context: context)
    precondition(post.trackingStatus(account: account) == .off && post.trackingStatus(account: nil) == .chooseAccount)
    try await service.startTracking(post, account: account)
    guard case .on(let next) = post.trackingStatus(account: account) else { preconditionFailure("Starting must turn tracking on") }
    precondition(next > .now && PublishedPost.TrackingStatus.on(next: next).label().hasPrefix("Next refresh in"))
    precondition(PublishedPost.TrackingStatus.on(next: .now).label() == "Refreshing soon")
    try service.setTrackingPaused(true, for: post)
    precondition(post.trackingStatus(account: account) == .off)
    post.analyticsState = .reconnectRequired
    precondition(post.trackingStatus(account: account) == .reconnect)
    print("PASS: tracking starts, shows the next refresh and stops")
  }

  @MainActor static func verifyDefaultAgents() {
    let preferences = Preferences()
    let last = ModelRef(providerID: UUID(), modelID: "last"), chosen = ModelRef(providerID: UUID(), modelID: "chosen")
    preferences.remember(last, for: .rewrite)
    precondition(preferences.agent(for: .report) == last && preferences.agent(for: .flowStep) == last)
    preferences.setDefaultAgent(chosen, for: .flowStep)
    precondition(preferences.agent(for: .flowStep) == chosen && preferences.agent(for: .report) == last)
    precondition(Preferences().defaultAgent(.flowStep) == chosen, "The choice must be saved")
    preferences.setDefaultAgent(nil, for: .flowStep)
    precondition(preferences.defaultAgent(.flowStep) == nil && preferences.agent(for: .flowStep) == last)
    print("PASS: default agents for flow steps and reports")
  }
}
