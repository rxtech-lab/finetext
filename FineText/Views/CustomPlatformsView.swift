import SwiftUI

/// The library stays separate from the editor so each action has its own view.
struct CustomPlatformsSheet: View {
  @Environment(Preferences.self) private var preferences
  @Environment(\.dismiss) private var dismiss
  @State private var editing: CustomPlatform?
  @State private var pendingDeletion: CustomPlatform?
  @State private var toast: Toast?

  var body: some View {
    NavigationStack {
      Group {
        if preferences.customPlatforms.isEmpty {
          ContentUnavailableView(LocalizableKey.noCustomPlatforms.string, systemImage: "slider.horizontal.3",
                                 description: Text(LocalizableKey.customPlatformsHint.string))
        } else {
          List {
            ForEach(groups, id: \.folder) { group in
              Section {
                ForEach(group.platforms) { row($0) }
              } header: {
                if let folder = group.folder {
                  Label(CustomPlatform.path(folder).joined(separator: " › "), systemImage: "folder")
                }
              }
            }
          }
        }
      }
      .navigationTitle(LocalizableKey.customPlatforms.string)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(LocalizableKey.done.string) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        ToolbarItem(placement: .primaryAction) {
          Button(LocalizableKey.newCustomPlatform.string, systemImage: "plus") {
            Haptics.tap()
            editing = CustomPlatform(name: "", instruction: "")
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(width: 440, height: 540)
    .overlay(alignment: .bottom) {
      if let toast {
        Label(toast.message, systemImage: toast.symbol)
          .padding(12)
          .background(.regularMaterial, in: Capsule())
          .padding()
          .allowsHitTesting(false)
      }
    }
    .task(id: toast?.id) {
      guard toast != nil else { return }
      do {
        try await Task.sleep(for: .seconds(2))
        toast = nil
      } catch {}
    }
    .confirmationDialog(
      LocalizableKey.deleteCustomPlatform.string,
      isPresented: Binding(
        get: { pendingDeletion != nil },
        set: { if !$0 { pendingDeletion = nil } }
      ),
      titleVisibility: .visible,
      presenting: pendingDeletion
    ) { platform in
      Button(LocalizableKey.delete.string, role: .destructive) {
        preferences.deleteCustomPlatform(platform.id)
        toast = Toast(message: LocalizableKey.customPlatformDeleted.string, symbol: "trash")
        Haptics.success()
      }
      Button(LocalizableKey.cancel.string, role: .cancel) {}
    } message: { platform in
      Text("“\(platform.name)”\n\(LocalizableKey.customPlatformHistoryHint.string)")
    }
    .sheet(item: $editing) { platform in
      CustomPlatformEditorSheet(platform: platform) { message, symbol in
        toast = Toast(message: message, symbol: symbol)
        Haptics.success()
      }
    }
  }

  /// Top-level presets first, then one section per submenu path.
  private var groups: [(folder: String?, platforms: [CustomPlatform])] {
    let platforms = preferences.customPlatforms
    let root = platforms.filter { $0.folder == nil }
    let folders = Set(platforms.compactMap(\.folder)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    return (root.isEmpty ? [] : [(nil, root)]) + folders.map { folder in (folder, platforms.filter { $0.folder == folder }) }
  }

  private func row(_ platform: CustomPlatform) -> some View {
    Button {
      Haptics.tap()
      editing = platform
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Label(platform.name, systemImage: platform.icon).font(.headline)
          Text(platform.instruction).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
        Spacer()
        Image(systemName: "chevron.right").foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.vertical, 4)
    .contextMenu {
      Button(LocalizableKey.deleteCustomPlatform.string, systemImage: "trash", role: .destructive) {
        pendingDeletion = platform
      }
    }
  }
}

struct CustomPlatformEditorSheet: View {
  @Environment(Preferences.self) private var preferences
  @Environment(\.dismiss) private var dismiss
  @State private var platform: CustomPlatform
  @State private var confirmDelete = false
  @FocusState private var nameFocused: Bool
  @State private var variant: CustomPlatform.Variant?
  @State private var invalidLimit = false
  private let icons = ["slider.horizontal.3", "text.bubble", "paperplane", "megaphone", "newspaper", "envelope",
                       "globe", "link", "briefcase", "person.2", "camera", "play.rectangle", "music.note", "star", "bolt", "heart"]
  let onComplete: (String, String) -> Void

  init(platform: CustomPlatform, onComplete: @escaping (String, String) -> Void) {
    _platform = State(initialValue: platform)
    self.onComplete = onComplete
  }

  private var isExisting: Bool { preferences.customPlatforms.contains { $0.id == platform.id } }
  private var folder: Binding<String> {
    Binding(get: { platform.folder ?? "" }, set: { platform.folder = $0.isEmpty ? nil : $0 })
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField(LocalizableKey.platformName.string, text: $platform.name)
            .focused($nameFocused)
          HStack {
            TextField(LocalizableKey.customPlatformFolder.string, text: folder,
                      prompt: Text(LocalizableKey.customPlatformFolderPrompt.string))
            let existing = CustomPlatform.folders(in: preferences.customPlatforms)
            if !existing.isEmpty {
              Menu {
                Button(LocalizableKey.topLevel.string) { platform.folder = nil }
                Divider()
                ForEach(existing, id: \.self) { path in
                  Button(CustomPlatform.path(path).joined(separator: " › ")) {
                    Haptics.tap()
                    platform.folder = path
                  }
                }
              } label: {
                Image(systemName: "folder")
              }
              .menuStyle(.borderlessButton)
              .fixedSize()
              .help(LocalizableKey.chooseExistingMenu.string)
            }
          }
          Text(LocalizableKey.customPlatformFolderHint.string).font(.caption).foregroundStyle(.secondary)
        }
        Section {
          LabeledContent(LocalizableKey.platformIcon.string) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32)), count: 8), spacing: 6) {
              ForEach(icons, id: \.self) { icon in
                Button {
                  platform.symbol = icon
                } label: {
                  Image(systemName: icon)
                    .frame(width: 32, height: 28)
                    .background(icon == platform.icon ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(icon == platform.icon ? Color.white : Color.primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(icon)
                .accessibilityAddTraits(icon == platform.icon ? .isSelected : [])
              }
            }
            .fixedSize()
          }
          PlatformRuleFields(tone: $platform.tone, limit: $platform.characterLimit, invalid: $invalidLimit, inherits: false)
          TextField(LocalizableKey.rewriteInstructions.string, text: $platform.instruction, axis: .vertical)
            .lineLimit(3...8)
        } footer: {
          Text(LocalizableKey.customInstructionHint.string)
        }
        Section {
          ForEach(platform.variants ?? []) { item in
            Button {
              variant = item
            } label: {
              HStack {
                Label(item.name, systemImage: platform.icon)
                Spacer()
                Text((item.tone ?? platform.tone ?? .natural).title).foregroundStyle(.secondary)
                if let limit = item.characterLimit ?? platform.characterLimit {
                  Text(LocalizableKey.characterCount.format(limit)).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
          Button(LocalizableKey.platformAddVariant.string, systemImage: "plus") { variant = .init() }
        } header: {
          Text(LocalizableKey.platformVariants.string)
        } footer: {
          Text(LocalizableKey.platformVariantHint.string)
        }
        if isExisting {
          Button(LocalizableKey.deleteCustomPlatform.string, role: .destructive) { confirmDelete = true }
        }
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .sheet(item: $variant) { item in
        PlatformVariantSheet(item: item, siblings: platform.variants ?? []) { updated in
          var variants = platform.variants ?? []
          if let index = variants.firstIndex(where: { $0.id == item.id }) {
            if let updated { variants[index] = updated } else { variants.remove(at: index) }
          } else if let updated {
            variants.append(updated)
          }
          platform.variants = variants
        }
      }
      .navigationTitle(isExisting ? LocalizableKey.editCustomPlatform.string : LocalizableKey.newCustomPlatform.string)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(LocalizableKey.cancel.string, role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(LocalizableKey.save.string) {
            let message = isExisting ? LocalizableKey.customPlatformUpdated.string : LocalizableKey.customPlatformSaved.string
            preferences.saveCustomPlatform(platform)
            onComplete(message, "checkmark.circle")
            dismiss()
          }
          .keyboardShortcut(.defaultAction)
          .disabled(invalidLimit || platform.name.trimmed.isEmpty)
        }
      }
    }
    .frame(width: 510, height: 630)
    .onAppear { nameFocused = true }
    .confirmationDialog(LocalizableKey.deleteCustomPlatform.string, isPresented: $confirmDelete) {
      Button(LocalizableKey.delete.string, role: .destructive) {
        preferences.deleteCustomPlatform(platform.id)
        onComplete(LocalizableKey.customPlatformDeleted.string, "trash")
        dismiss()
      }
    } message: {
      Text(LocalizableKey.customPlatformHistoryHint.string)
    }
  }
}

private struct PlatformRuleFields: View {
  @Binding var tone: Tone?
  @Binding var limit: Int?
  @Binding var invalid: Bool
  let inherits: Bool
  @State private var invalidText: String?

  var body: some View {
    Picker(LocalizableKey.tone.string, selection: Binding(
      get: { inherits ? tone : tone ?? .natural }, set: { tone = $0 }
    )) {
      if inherits { Text(LocalizableKey.platformInherit.string).tag(nil as Tone?) }
      ForEach(Tone.allCases) { value in
        Text(value.title).tag(Optional(value))
      }
    }
    TextField(LocalizableKey.platformLimit.string, text: Binding(
      get: { invalidText ?? limit.map(String.init) ?? "" },
      set: { raw in
        let value = raw.trimmed
        invalid = !value.isEmpty && (Int(value) ?? 0) <= 0
        invalidText = invalid ? raw : nil
        if !invalid { limit = Int(value) }
      }
    ), prompt: Text(inherits ? LocalizableKey.platformInherit.string : LocalizableKey.platformUnlimited.string))
    if invalid { Text(LocalizableKey.platformInvalidLimit.string).foregroundStyle(.red) }
  }
}

private struct PlatformVariantSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State var item: CustomPlatform.Variant
  let siblings: [CustomPlatform.Variant]
  let save: (CustomPlatform.Variant?) -> Void
  @State private var invalid = false
  @State private var confirmDelete = false
  private var editing: Bool { siblings.contains { $0.id == item.id } }
  private var duplicate: Bool {
    siblings.contains { $0.id != item.id && $0.name.localizedCaseInsensitiveCompare(item.name.trimmed) == .orderedSame }
  }

  var body: some View {
    NavigationStack {
      Form {
        TextField(LocalizableKey.platformVariantName.string, text: $item.name)
        if duplicate { Text(LocalizableKey.platformVariantDuplicate.string).foregroundStyle(.red) }
        PlatformRuleFields(tone: $item.tone, limit: $item.characterLimit, invalid: $invalid, inherits: true)
        TextField(LocalizableKey.rewriteInstructions.string, text: $item.instruction, axis: .vertical).lineLimit(3...8)
        if editing {
          Button(LocalizableKey.platformDeleteVariant.string, role: .destructive) { confirmDelete = true }
        }
      }
      .formStyle(.grouped)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .navigationTitle(editing ? LocalizableKey.platformEditVariant.string : LocalizableKey.platformAddVariant.string)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(LocalizableKey.cancel.string) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(LocalizableKey.save.string) {
            item.name = item.name.trimmed
            item.instruction = item.instruction.trimmed
            save(item)
            dismiss()
          }
          .disabled(item.name.trimmed.isEmpty || invalid || duplicate)
          .keyboardShortcut(.defaultAction)
        }
      }
    }
    .frame(width: 460, height: 370)
    .confirmationDialog(LocalizableKey.platformDeleteVariant.string, isPresented: $confirmDelete) {
      Button(LocalizableKey.delete.string, role: .destructive) { save(nil); dismiss() }
    }
  }
}

struct ManagePlatformsButton: View {
  @State private var showing = false
  var body: some View {
    Button(LocalizableKey.customPlatforms.string, systemImage: "slider.horizontal.3") { showing = true }
      .sheet(isPresented: $showing) { CustomPlatformsSheet() }
  }
}

/// Keep a saved destination usable after its library entry changes or is deleted.
struct DestinationPlatformPicker: View {
  @Environment(Preferences.self) private var preferences
  let platform: PublishingPlatform
  let custom: CustomPlatform?
  let platforms: [PublishingPlatform]
  let select: (PublishingPlatform, CustomPlatform?) -> Void

  var body: some View {
    let library = preferences.customPlatforms
    let frozen = custom.map { !library.contains($0) } == true
    Picker("Platform", selection: Binding(
      get: { frozen ? "saved" : custom?.presetID ?? platform.rawValue },
      set: { id in
        if let value = library.first(where: { $0.presetID == id }) { select(.custom, value) }
        else if let value = PublishingPlatform(rawValue: id) { select(value, nil) }
      }
    )) {
      ForEach(platforms.filter { $0 != .custom }) { item in
        Label(item.displayName, systemImage: item.symbolName).tag(item.rawValue)
      }
      if platforms.contains(.custom) {
        Section(LocalizableKey.customPlatforms.string) {
          if custom == nil && platform == .custom { Text("Select a platform").tag(platform.rawValue) }
          if frozen, let custom { Label("\(custom.name) (saved)", systemImage: custom.icon).tag("saved") }
          ForEach(library) { item in
            Label((item.folderPath + [item.name]).joined(separator: " › "), systemImage: item.icon).tag(item.presetID)
          }
        }
      }
    }
    .disabled(platforms.count == 1 && platform != .custom)
    if platforms.contains(.custom) { ManagePlatformsButton() }
  }
}
