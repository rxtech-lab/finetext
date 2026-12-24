import Foundation

/// One source file of an animation.
struct MotionFile: Equatable, Sendable {
  let path, source: String
}

/// The source files of one animation: `Composition.tsx`, and any scenes and helpers it imports.
///
/// `text` holds all of them in one string: the composition first, then each other file below a line with its path.
/// An animation in a single file is just its source, so drafts, prompts and saved videos from before still work.
struct MotionFiles: Equatable, Sendable {
  static let entry = "src/Composition.tsx"
  static let header = "// @file "
  /// Film Studio and the preview register the component in these files.
  private static let managed: Set<String> = ["src/index.ts", "src/index.tsx", "src/root.tsx"]

  private(set) var sources: [String: String] = [:]

  init(_ text: String) {
    var path = Self.entry
    var lines = [String]()
    func close() {
      let source = lines.joined(separator: "\n")
      // Text for the agent also names the composition, so nothing comes before the first path.
      if path != Self.entry || !source.trimmed.isEmpty { sources[path] = source }
    }
    for line in text.components(separatedBy: "\n") {
      if line.hasPrefix(Self.header) {
        close()
        path = line.dropFirst(Self.header.count).trimmingCharacters(in: .whitespacesAndNewlines)
        lines = []
      } else {
        lines.append(line)
      }
    }
    close()
  }

  /// A project saved in Film Studio.
  init(project: [MotionFile]) {
    for file in project where !Self.managed.contains(file.path.lowercased()) { sources[file.path] = file.source }
  }

  var paths: [String] {
    let others = sources.keys.filter { $0 != Self.entry }.sorted { $0.compare($1, options: .numeric) == .orderedAscending }
    return (sources[Self.entry] == nil ? [] : [Self.entry]) + others
  }
  var isSingle: Bool { paths == [Self.entry] }

  var text: String {
    let others = paths.filter { $0 != Self.entry }.map(section)
    return ([sources[Self.entry] ?? ""] + others).joined(separator: "\n")
  }

  /// The same text with every file named, for the agent and the chat.
  var listing: String { isSingle ? text : paths.map(section).joined(separator: "\n") }

  private func section(_ path: String) -> String { "\(Self.header)\(path)\n\(sources[path] ?? "")" }

  // MARK: - Changes

  /// Create or replace files. If one can't be saved, none are.
  func writing(_ files: [MotionFile], deleting deleted: [String] = []) throws -> MotionFiles {
    guard !files.isEmpty || !deleted.isEmpty else {
      throw MotionDesignSession.StepError("Pass files, each with a path and its complete source.")
    }
    var result = self
    var written = Set<String>()
    for path in deleted {
      let path = Self.normalized(path)
      guard path != Self.entry, result.sources.removeValue(forKey: path) != nil else {
        throw MotionDesignSession.StepError("\(path) can’t be deleted. No files were changed. The files are: \(paths.joined(separator: ", ")).")
      }
    }
    for file in files {
      let path = try result.destination(file.path)
      guard !file.source.trimmed.isEmpty, written.insert(path).inserted else {
        throw MotionDesignSession.StepError("Pass \(path) once, with its complete source. No files were changed.")
      }
      result.sources[path] = Self.clean(file.source)
    }
    return result
  }

  /// Apply edits in order. If one doesn't match, none are applied.
  func editing(_ edits: [MotionEdit]) throws -> MotionFiles {
    guard !edits.isEmpty else { throw MotionDesignSession.StepError("Pass at least one edit with old_string and new_string.") }
    var result = self
    for (index, edit) in edits.enumerated() {
      func failure(_ reason: String) -> MotionDesignSession.StepError {
        .init("Edit \(index + 1) of \(edits.count): \(reason) No edits were applied. Read the current files to see them.\n\(edit.old.prefix(300))")
      }
      let path = edit.path.map(Self.normalized)
      if let path, result.sources[path] == nil {
        throw failure("There is no file \(path). The files are: \(result.paths.joined(separator: ", ")).")
      }
      let places = edit.old.isEmpty ? [] : (path.map { [$0] } ?? result.paths).flatMap { path in
        Array(repeating: path, count: result.sources[path]!.components(separatedBy: edit.old).count - 1)
      }
      guard places.count == 1 else {
        let found = Set(places).count > 1 ? " It is in \(Set(places).sorted().joined(separator: ", ")). Pass the path." : ""
        throw failure("old_string must match exactly one place, including indentation.\(found)")
      }
      result.sources[places[0]] = result.sources[places[0]]!.replacingOccurrences(of: edit.old, with: Self.clean(edit.new))
    }
    return result
  }

  /// The path to save a file at. Existing files keep their exact name.
  private func destination(_ value: String) throws -> String {
    let path = Self.normalized(value)
    if sources[path] != nil { return path }
    if let existing = sources.keys.first(where: { $0.lowercased() == path.lowercased() }) {
      throw MotionDesignSession.StepError("This file already exists as \(existing). No files were changed.")
    }
    guard path.wholeMatch(of: /src\/(?:[A-Za-z0-9_\-][A-Za-z0-9_.\-]*\/)*[A-Za-z0-9_\-][A-Za-z0-9_.\-]*\.tsx?/) != nil else {
      throw MotionDesignSession.StepError("Use a ts or tsx path in src, such as src/scenes/City.tsx, not \(value). No files were changed.")
    }
    guard !Self.managed.contains(path.lowercased()) else {
      throw MotionDesignSession.StepError("FineText writes \(path). Start the film from \(Self.entry). No files were changed.")
    }
    return path
  }

  private static func normalized(_ value: String) -> String {
    var path = value.trimmed
    while path.hasPrefix("./") || path.hasPrefix("/") { path = String(path.drop { $0 == "." || $0 == "/" }) }
    return path.hasPrefix("src/") ? path : "src/" + path
  }

  /// Agents may copy the path lines they see in a listing. They would split the file here.
  static func clean(_ source: String) -> String {
    guard source.contains(header) else { return source }
    return source.components(separatedBy: "\n").filter { !$0.hasPrefix(header) }.joined(separator: "\n")
  }

  // MARK: - Imports

  /// Whether an import such as `../theme` leads to one of these files.
  func resolves(_ specifier: String, from path: String) -> Bool {
    var parts = path.split(separator: "/").dropLast()
    for part in specifier.split(separator: "/") where part != "." {
      if part != ".." { parts.append(part) } else if parts.count > 1 { parts.removeLast() } else { return false }
    }
    let base = parts.joined(separator: "/")
    return ["", ".ts", ".tsx", ".js", ".jsx", ".json", "/index.ts", "/index.tsx", "/index.js", "/index.jsx"]
      .contains { sources[base + $0] != nil }
  }
}
