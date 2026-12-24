import SwiftUI

struct DraftHistorySheet: View {
  @Environment(StudioController.self) private var studio
  @Environment(\.dismiss) private var dismiss
  let draft: ContentDraft
  @State private var versions: [DraftVersion] = []
  @State private var selection: UUID?
  @State private var comparesCurrent = false

  private var selected: DraftVersion? { versions.first { $0.id == selection } }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Version History").font(.headline)
          Text(draft.displayTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      .padding(18)
      Divider()
      if versions.isEmpty {
        ContentUnavailableView("No Versions Yet", systemImage: "clock.arrow.circlepath",
          description: Text("A version is saved whenever the assistant or a flow changes this draft."))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack(spacing: 0) {
          List(versions, selection: $selection) { version in
            row(version)
          }
          .listStyle(.sidebar)
          .frame(width: 230)
          Divider()
          if let selected { detail(selected) }
        }
      }
    }
    .frame(minWidth: 740, idealWidth: 820, maxWidth: .infinity, minHeight: 500, idealHeight: 600, maxHeight: .infinity)
    .task(id: draft.updatedAt) { load() }
  }

  private func load() {
    versions = draft.versions(in: studio.context)
    if selected == nil { selection = versions.first?.id }
  }

  private func row(_ version: DraftVersion) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: version.source.symbolName).foregroundStyle(.tint).frame(width: 18)
      VStack(alignment: .leading, spacing: 2) {
        Text("Version \(version.number)").font(.callout.weight(.medium))
        Group {
          Text(version.note.isEmpty ? version.source.title : version.note).font(.caption).lineLimit(2)
          Text(version.createdAt, format: .relative(presentation: .named)).font(.caption2)
        }
        .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4)
    .tag(version.id)
  }

  private func detail(_ version: DraftVersion) -> some View {
    let previous = versions.first { $0.number < version.number }
    let diff = comparesCurrent ? TextDiff(from: version.text, to: draft.originalText)
      : TextDiff(from: previous?.text ?? "", to: version.text)
    let isCurrent = version.text == draft.originalText && version.title == draft.title
    return VStack(spacing: 0) {
      HStack {
        Picker("Compare", selection: $comparesCurrent) {
          Text("Changes in this version").tag(false)
          Text("Since this version").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        Spacer()
        DraftDiffCounts(diff: diff)
      }
      .padding(14)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Text(version.title.isEmpty ? "Untitled Draft" : version.title).font(.title3.bold())
          DraftDiffView(diff: diff)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
      }
      Divider()
      HStack {
        Text(isCurrent ? "This is the current draft." : "Restoring adds a new version. Nothing is lost.")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Restore Version \(version.number)") {
          studio.restoreVersion(version, of: draft)
          selection = nil
          load()
        }
        .buttonStyle(.borderedProminent)
        .disabled(isCurrent)
      }
      .padding(14)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
