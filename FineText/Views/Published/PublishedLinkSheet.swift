import SwiftData
import SwiftUI

struct EditPublishedPostSheet: View {
  let post: PublishedPost
  let onSave: () -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.modelContext) private var context
  @Query(sort: \PublishingAccount.connectedAt) private var accounts: [PublishingAccount]
  @State private var selectedID: UUID?
  @State private var saving = false
  @State private var failure: String?

  private var eligible: [PublishingAccount] { accounts.filter { post.acceptsTrackingAccount($0) } }
  private var selected: PublishingAccount? { eligible.first { $0.id == selectedID } }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Label(post.platform.displayName, systemImage: post.platform.symbolName).font(.headline)
          Text(post.title.isEmpty ? post.caption : post.title).lineLimit(2)
          LabeledContent("Published", value: post.publishedAt.formatted(date: .abbreviated, time: .shortened))
        }
        Section {
          if post.accountID != nil && !eligible.contains(where: { $0.id == post.accountID }) {
            Label("\(post.accountHandle) is unavailable for analytics.", systemImage: "exclamationmark.triangle")
              .foregroundStyle(.secondary)
          }
          Picker("Account", selection: $selectedID) {
            Text("Choose Account").tag(UUID?.none)
            ForEach(eligible) { account in
              Text(account.accountLabel).tag(Optional(account.id))
            }
          }
          .disabled(eligible.isEmpty)
          .accessibilityIdentifier("published.edit.account")
        } header: {
          Text("Analytics")
        } footer: {
          if eligible.isEmpty {
            Text("Connect a \(post.platform.displayName) account with analytics access in Accounts, then edit this post again.")
          } else {
            Text("Choose the account that published this post. Changing accounts keeps your history and stops any scheduled refreshes.")
          }
        }
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle("Edit Published Post")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            guard let selected else { return }
            saving = true
            Task {
              defer { saving = false }
              do {
                try await PerformanceTrackingService(context: context).changeTrackingAccount(for: post, to: selected)
                dismiss()
                onSave()
              } catch { failure = error.localizedDescription }
            }
          }
          .disabled(selected == nil || selectedID == post.accountID)
        }
      }
      .disabled(saving)
      .interactiveDismissDisabled(saving)
      .overlay { if saving { ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
      .alert("Couldn’t change account", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        Button("OK", role: .cancel) {}
      } message: { Text(failure ?? "") }
    }
    #if os(macOS)
    .frame(width: 480, height: 390)
    #endif
    .onAppear { selectedID = eligible.first { $0.id == post.accountID }?.id }
    .sensoryFeedback(.selection, trigger: selectedID)
    .sensoryFeedback(.error, trigger: failure) { _, new in new != nil }
  }
}

/// Published starts at the draft list. Composer already knows the draft and post.
struct PublishedLinkSheet: View {
  var source: PlatformComposition?
  var draftID: UUID?
  let onSave: (PublishedPost) -> Void
  @Environment(\.dismiss) private var dismiss
  @Query(filter: #Predicate<ContentDraft> { !$0.isArchived }, sort: \ContentDraft.updatedAt, order: .reverse)
  private var drafts: [ContentDraft]
  @Query(sort: \PlatformComposition.updatedAt, order: .reverse) private var compositions: [PlatformComposition]
  @State private var search = ""
  @State private var path: [Step] = []

  private enum Step: Hashable {
    case posts(UUID)
    case link(UUID, UUID)
  }

  private var postsByDraft: [UUID: [PlatformComposition]] {
    PublishedLink.postsByDraft(compositions)
  }

  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if let source {
          linkForm(source)
        } else {
          draftList
        }
      }
      .navigationDestination(for: Step.self) { step in
        switch step {
        case .posts(let id):
          if let draft = drafts.first(where: { $0.id == id }) {
            postList(draft)
          } else {
            ContentUnavailableView("Draft no longer available", systemImage: "doc")
          }
        case .link(let draftID, let id):
          if drafts.contains(where: { $0.id == draftID }),
             let post = postsByDraft[draftID]?.first(where: { $0.id == id }) {
            linkForm(post)
          } else {
            ContentUnavailableView("Post no longer available", systemImage: "doc")
          }
        }
      }
    }
    #if os(macOS)
    .frame(width: 540, height: 510)
    #else
    .sensoryFeedback(.selection, trigger: path)
    #endif
  }

  private var draftList: some View {
    let groups = postsByDraft
    let query = search.trimmed
    let choices = drafts.filter { groups[$0.id] != nil }
    let matches = choices.filter {
      query.isEmpty || $0.displayTitle.localizedStandardContains(query) || $0.originalText.localizedStandardContains(query)
    }
    let rows = List(matches) { draft in
      let count = groups[draft.id]?.count ?? 0
      Button {
        path.append(.posts(draft.id))
      } label: {
        HStack(spacing: 12) {
          Image(systemName: "doc.text").foregroundStyle(.tint)
          VStack(alignment: .leading, spacing: 4) {
            Text(draft.displayTitle).font(.headline).lineLimit(2)
            Text("\(count) \(count == 1 ? "post" : "posts") · Updated \(draft.updatedAt.formatted(.relative(presentation: .named)))")
              .font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          if draft.id == draftID {
            Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("Current draft")
          }
          chevron
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("published.draft." + draft.displayTitle)
    }
    .overlay {
      if choices.isEmpty {
        ContentUnavailableView("No Composer Posts", systemImage: "square.and.pencil",
                               description: Text("Create a post in Composer before adding its published link."))
      } else if matches.isEmpty {
        ContentUnavailableView.search(text: query)
      }
    }

    return Group {
      #if os(macOS)
      LibraryColumn(prompt: "Search drafts", searchText: $search) { rows }
      #else
      rows.searchable(text: $search, prompt: "Search drafts")
      #endif
    }
    .navigationTitle("Choose Draft")
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
    }
  }

  private func postList(_ draft: ContentDraft) -> some View {
    let posts = postsByDraft[draft.id] ?? []
    return List {
      Section(draft.displayTitle) {
        ForEach(posts) { post in
          Button {
            path.append(.link(draft.id, post.id))
          } label: {
            HStack(spacing: 12) {
              Image(systemName: post.destinationSymbol).foregroundStyle(.tint).frame(width: 24)
              VStack(alignment: .leading, spacing: 4) {
                Text(post.destinationName).font(.headline)
                Text(post.title.trimmed.isEmpty ? post.outputCaption : post.title)
                  .lineLimit(2).foregroundStyle(.secondary)
                Text(post.updatedAt.formatted(date: .abbreviated, time: .shortened))
                  .font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              chevron
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("published.choice." + post.destinationName)
        }
      }
    }
    .overlay {
      if posts.isEmpty { ContentUnavailableView("No Composer Posts", systemImage: "square.and.pencil") }
    }
    .navigationTitle("Choose Post")
  }

  private var chevron: some View {
    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
      .accessibilityHidden(true)
  }

  private func linkForm(_ post: PlatformComposition) -> some View {
    PublishedLinkForm(composition: post, draftTitle: drafts.first { $0.id == post.draftID }?.displayTitle,
                      cancel: source == nil ? nil : { dismiss() }) { receipt in
      dismiss()
      onSave(receipt)
    }
    .id(post.id)
  }
}

private struct PublishedLinkForm: View {
  let composition: PlatformComposition
  let draftTitle: String?
  let cancel: (() -> Void)?
  let onSave: (PublishedPost) -> Void
  @Environment(\.modelContext) private var context
  @Query private var runs: [WorkflowRun]
  @Query(sort: \PublishingAccount.connectedAt) private var accounts: [PublishingAccount]
  @FocusState private var focusURL: Bool
  @State private var url = ""
  @State private var accountID: UUID?
  @State private var apiID = ""
  @State private var date = Date.now
  @State private var failure: String?

  private var platform: PublishingPlatform { composition.platform }
  private var eligible: [PublishingAccount] {
    guard platform != .medium else { return [] }
    return accounts.filter {
      $0.platform == platform && $0.analyticsPermission.canCollectAnalytics &&
        (!$0.isSimulated || FineTextSession.current == .demo)
    }
  }
  private var account: PublishingAccount? { eligible.first { $0.id == accountID } }
  private var link: PublishedLink? { PublishedLink(url, platform: platform, apiID: accountID == nil ? "" : apiID) }
  private var needsID: Bool {
    accountID != nil && PublishedLink(url, platform: platform)?.remoteID == nil
  }
  private var canSave: Bool {
    guard let link, link.url.absoluteString != composition.publishURL?.trimmed else { return false }
    return accountID == nil || (account != nil && link.remoteID != nil)
  }

  var body: some View {
    Form {
      Section {
        Label(composition.destinationName, systemImage: composition.destinationSymbol).font(.headline)
        Text(composition.title.trimmed.isEmpty ? composition.outputCaption : composition.title)
          .lineLimit(2).foregroundStyle(.secondary)
      } header: {
        if let draftTitle { Text(draftTitle).lineLimit(1) }
      }

      Section {
        TextField("Post URL", text: $url, prompt: Text("https://…"))
          .accessibilityIdentifier("published.url")
          .focused($focusURL)
          .onAppear { if cancel != nil { focusURL = true } }
          .autocorrectionDisabled()
          #if os(iOS)
          .keyboardType(.URL).textInputAutocapitalization(.never)
          #endif
          .onChange(of: url) { apiID = "" }
        DatePicker("Published", selection: $date, in: ...Date.now)
      } footer: {
        if !url.trimmed.isEmpty && (PublishedLink(url, platform: platform) == nil || url.trimmed == composition.publishURL?.trimmed) {
          Text("Enter the live post’s HTTPS link for \(platform.displayName).").foregroundStyle(.orange)
        } else {
          Text("After publishing, paste the live link here. Saving marks this revision as published in Composer.")
        }
      }

      Section {
        Picker("Tracking", selection: $accountID) {
          Text("Manual").tag(UUID?.none)
          ForEach(eligible) { Text($0.accountLabel).tag(Optional($0.id)) }
        }
        .disabled(eligible.isEmpty)
        if needsID {
          TextField("API post ID", text: $apiID).autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
        }
      } footer: {
        if let account {
          if needsID {
            Text("This link doesn’t include the analytics ID. Enter the platform’s API post ID or choose Manual.")
          } else if account.isMetered {
            Text("Refreshes use FineText points and your \(platform.displayName) API budget. Adding the link is free.")
          } else {
            Text("Each refresh uses FineText points. Adding the link is free.")
          }
        } else if platform == .medium {
          Text("Log Views, Reads, Claps, and Responses free in Published. Automatic tracking requires a verified public Medium publication.")
        } else {
          let metric = (MetricKey.nativeKeys(for: platform).first ?? .views).displayName.lowercased()
          Text(eligible.isEmpty
            ? "Record \(metric) manually in Published. No account with analytics access is available."
            : "Record \(metric) manually or choose an account to fetch metrics.")
        }
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Add Published Link")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    .sensoryFeedback(.selection, trigger: accountID)
    #endif
    .toolbar {
      if let cancel {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
      }
      ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!canSave) }
    }
    .alert("Couldn’t save link", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK") {}
    } message: { Text(failure ?? "") }
  }

  private func save() {
    guard let link, canSave else { return }
    let run = runs.first { $0.id == composition.runID }
    do {
      let post = try PublishingService(context: context).attachLivePostURL(
        link, for: composition, account: account,
        workflowName: run?.workflowName ?? "Browser", workflowVersionNumber: run?.workflowVersionNumber ?? 1,
        publishedAt: date
      )
      onSave(post)
    } catch {
      failure = error.localizedDescription
    }
  }
}

struct AudienceAction: Identifiable {
  let id = UUID()
  let post: PublishedPost
  var editing = false
}

struct AudienceMenu: View {
  let post: PublishedPost
  @Binding var action: AudienceAction?

  var body: some View {
    if post.platform == .medium {
      Button("Log Stats (Free)…", systemImage: "plus.circle") { action = AudienceAction(post: post) }
        .accessibilityIdentifier("published.record")
      if !post.manualCounts.isEmpty {
        Button("Edit Stats…", systemImage: "pencil.line") { action = AudienceAction(post: post, editing: true) }
          .accessibilityIdentifier("published.editCount")
      }
      Divider()
    } else if let metric = post.audienceMetric {
      Button("Record \(metric.displayName)…", systemImage: "plus.circle") { action = AudienceAction(post: post) }
        .accessibilityIdentifier("published.record")
      if !post.manualCounts.isEmpty {
        Button("Edit \(metric.displayName)…", systemImage: "pencil.line") { action = AudienceAction(post: post, editing: true) }
          .accessibilityIdentifier("published.editCount")
      }
      Divider()
    }
  }
}

struct RecordAudienceSheet: View {
  @Environment(StudioController.self) private var studio
  let action: AudienceAction
  let onSave: () -> Void
  @Environment(\.modelContext) private var context
  @Environment(\.dismiss) private var dismiss
  @State private var selectedID: UUID?
  @State private var count = ""
  @State private var mediumViews = ""
  @State private var mediumReads = ""
  @State private var mediumClaps = ""
  @State private var mediumResponses = ""
  @State private var failure: String?
  @State private var saving = false
  @State private var requestID = UUID()
  @FocusState private var focused: Bool

  init(action: AudienceAction, onSave: @escaping () -> Void) {
    self.action = action
    self.onSave = onSave
    if action.editing, let first = action.post.manualCounts.first {
      _selectedID = State(initialValue: first.id)
      if action.post.platform == .medium {
        _mediumViews = State(initialValue: first.value(for: .views).map(String.init) ?? "")
        _mediumReads = State(initialValue: first.value(for: .reads).map(String.init) ?? "")
        _mediumClaps = State(initialValue: first.value(for: .claps).map(String.init) ?? "")
        _mediumResponses = State(initialValue: first.value(for: .comments).map(String.init) ?? "")
      } else if let metric = action.post.audienceMetric {
        _count = State(initialValue: first.value(for: metric).map(String.init) ?? "")
      }
    }
  }

  private var post: PublishedPost { action.post }
  private var isMedium: Bool { post.platform == .medium }
  private var metric: MetricKey { post.audienceMetric ?? .views }
  private var selected: MetricSnapshot? {
    post.snapshots.first { $0.id == selectedID && post.canEditCount($0) }
  }
  private var value: Int? {
    guard let number = Int(count.trimmed), PublishedPost.audienceRange.contains(number) else { return nil }
    return number
  }

  private var parsedMediumMetrics: (metrics: [MetricKey: Int], hasInvalidInput: Bool) {
    let fields: [(MetricKey, String)] = [
      (.views, mediumViews),
      (.reads, mediumReads),
      (.claps, mediumClaps),
      (.comments, mediumResponses),
    ]
    var result: [MetricKey: Int] = [:]
    for (key, raw) in fields {
      let trimmed = raw.trimmed
      if trimmed.isEmpty { continue }
      guard let parsed = Int(trimmed), PublishedPost.audienceRange.contains(parsed) else {
        return ([:], true)
      }
      result[key] = parsed
    }
    return (result, false)
  }

  private var selectedMediumMetrics: [MetricKey: Int] {
    guard let selected else { return [:] }
    var result: [MetricKey: Int] = [:]
    for key in MediumStatsResolver.supportedKeys {
      if let v = selected.value(for: key) { result[key] = v }
    }
    return result
  }

  private var canSave: Bool {
    if isMedium {
      let parsed = parsedMediumMetrics
      guard !parsed.hasInvalidInput, !parsed.metrics.isEmpty else { return false }
      if action.editing {
        return selected != nil && parsed.metrics != selectedMediumMetrics
      }
      return true
    }
    return value != nil && (!action.editing || (selected != nil && value != selected?.value(for: metric)))
  }

  private func mediumSummary(for entry: MetricSnapshot) -> String {
    let parts = MediumStatsResolver.supportedKeys.compactMap { key -> String? in
      guard let val = entry.value(for: key) else { return nil }
      return "\(val.formatted()) \(key.displayName(for: .medium).lowercased())"
    }
    return "\(entry.capturedAt.formatted(date: .abbreviated, time: .standard)) · \(parts.joined(separator: ", "))"
  }

  private func loadMediumFields(from entry: MetricSnapshot?) {
    mediumViews = entry?.value(for: .views).map(String.init) ?? ""
    mediumReads = entry?.value(for: .reads).map(String.init) ?? ""
    mediumClaps = entry?.value(for: .claps).map(String.init) ?? ""
    mediumResponses = entry?.value(for: .comments).map(String.init) ?? ""
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Label(post.platform.displayName, systemImage: post.platform.symbolName).font(.headline)
          Text(post.title.isEmpty ? post.caption : post.title).lineLimit(2)
          if isMedium {
            Link(destination: MediumPublishingConnector.statsURL) {
              Label("Open Medium Stats", systemImage: "arrow.up.right.square")
            }
          }
        }
        Section {
          if action.editing {
            Picker("Recorded", selection: $selectedID) {
              ForEach(post.manualCounts) { entry in
                if isMedium {
                  Text(mediumSummary(for: entry)).tag(Optional(entry.id))
                } else {
                  Text("\(entry.capturedAt.formatted(date: .abbreviated, time: .standard)) · \(entry.formattedValue(for: metric))")
                    .tag(Optional(entry.id))
                }
              }
            }
            .accessibilityIdentifier("published.entry")
            .sensoryFeedback(.selection, trigger: selectedID)
          }
          if isMedium {
            mediumNumberField("Views", text: $mediumViews, focused: true)
            mediumNumberField("Reads", text: $mediumReads)
            mediumNumberField("Claps", text: $mediumClaps)
            mediumNumberField("Responses", text: $mediumResponses)
          } else {
            LabeledContent(metric.displayName) {
              TextField(metric.displayName, text: $count, prompt: Text("Total"))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($focused)
                .accessibilityIdentifier("published.count")
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            }
          }
        } footer: {
          if isMedium {
            if parsedMediumMetrics.hasInvalidInput {
              Text("Enter valid whole numbers of zero or more.").foregroundStyle(.red)
            } else if action.editing {
              Text("Leave blank fields empty to omit them (blank is never saved as 0). The original date and time stay the same.")
            } else {
              Text("Enter any combination of Views, Reads, Claps, and Responses from Medium Stats. Blank fields stay unmeasured (—). Manual entries are free.")
            }
          } else if !count.isEmpty && value == nil {
            Text("Enter a valid whole number of zero or more.").foregroundStyle(.red)
          } else if action.editing {
            Text("Only this manual entry will change. Its date and time will stay the same.")
          } else {
            Text("Enter the current total shown on \(post.platform.displayName). Manual entries are free.")
          }
        }
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle(isMedium ? (action.editing ? "Edit Medium Stats" : "Log Medium Stats") : "\(action.editing ? "Edit" : "Record") \(metric.displayName)")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button(isMedium && !action.editing ? "Save Snapshot (Free)" : "Save") { save() }
            .disabled(!canSave)
        }
      }
    }
    #if os(macOS)
    .frame(width: 480, height: isMedium ? (action.editing ? 470 : 420) : (action.editing ? 335 : 290))
    #endif
    .onAppear { focused = true }
    .onChange(of: selectedID) {
      if isMedium {
        loadMediumFields(from: selected)
      } else if let previous = selected?.value(for: metric) {
        count = String(previous)
      }
    }
    .onChange(of: count) { requestID = UUID() }
    .onChange(of: mediumViews) { requestID = UUID() }
    .onChange(of: mediumReads) { requestID = UUID() }
    .onChange(of: mediumClaps) { requestID = UUID() }
    .onChange(of: mediumResponses) { requestID = UUID() }
    .disabled(saving)
    .interactiveDismissDisabled(saving)
    .overlay { if saving { ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
    .sensoryFeedback(.error, trigger: failure) { _, new in new != nil }
    .alert("Couldn’t save the stats", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK") {}
    } message: { Text(failure ?? "") }
  }

  private func mediumNumberField(_ label: String, text: Binding<String>, focused isFirst: Bool = false) -> some View {
    LabeledContent(label) {
      let field = TextField(label, text: text, prompt: Text("Leave blank if unknown"))
        .labelsHidden()
        .multilineTextAlignment(.trailing)
        .monospacedDigit()
        .accessibilityIdentifier("published.medium.\(label.lowercased())")
      #if os(iOS)
      if isFirst {
        field.focused($focused).keyboardType(.numberPad)
      } else {
        field.keyboardType(.numberPad)
      }
      #else
      if isFirst {
        field.focused($focused)
      } else {
        field
      }
      #endif
    }
  }

  private func save() {
    let original = selected
    guard !saving, canSave, !action.editing || original != nil else { return }
    saving = true
    Task {
      defer { saving = false }
      do {
        var capture = Date.now
        var entryID = original?.manualEntryID ?? requestID
        var obsID = original?.id
        if isMedium {
          let metrics = parsedMediumMetrics.metrics
          if FineTextSession.current == .normal {
            try PerformanceTrackingService.registerOwner(post)
            let observation: PostServer.Observation
            if let original {
              observation = try await PostServer.correctMetrics(
                postID: post.id, platform: .medium, entryID: original.manualEntryID,
                capturedAt: original.capturedAt, previous: selectedMediumMetrics, metrics: metrics
              )
            } else {
              observation = try await PostServer.recordMetrics(
                postID: post.id, platform: .medium, metrics: metrics, key: requestID
              )
            }
            capture = Date(timeIntervalSince1970: observation.capturedAt)
            entryID = observation.manualEntryID ?? entryID
            obsID = observation.observationID ?? obsID
          }
          try PublishingService(context: context).recordMetrics(
            metrics, for: post, capturedAt: capture, entryID: entryID, observationID: obsID, correcting: original
          )
        } else if let value {
          if FineTextSession.current == .normal && post.platform != .flowcyBlog {
            try PerformanceTrackingService.registerOwner(post)
            let observation: PostServer.Observation
            if let original, let previous = original.value(for: metric) {
              observation = try await PostServer.correctCount(postID: post.id, platform: post.platform,
                entryID: original.manualEntryID, capturedAt: original.capturedAt, previous: previous, value: value)
            } else {
              observation = try await PostServer.record(postID: post.id, platform: post.platform, value: value, key: requestID)
            }
            capture = Date(timeIntervalSince1970: observation.capturedAt)
            entryID = observation.manualEntryID ?? entryID
            obsID = observation.observationID ?? obsID
          }
          try PublishingService(context: context).recordAudience(value, for: post, capturedAt: capture,
            entryID: entryID, correcting: original)
        }
        studio.writeReports(for: [post])
        dismiss()
        onSave()
      } catch { failure = error.localizedDescription }
    }
  }
}
