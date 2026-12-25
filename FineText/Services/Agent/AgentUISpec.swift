import Foundation

/// Standalone JSON value used by `AgentUISpec` so UI specs can be decoded, persisted,
/// and unit-tested without depending on external packages.
enum AgentUIValue: Codable, Hashable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([AgentUIValue])
  case object([String: AgentUIValue])

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let bool = try? container.decode(Bool.self) {
      self = .bool(bool)
    } else if let number = try? container.decode(Double.self) {
      self = .number(number)
    } else if let string = try? container.decode(String.self) {
      self = .string(string)
    } else if let array = try? container.decode([AgentUIValue].self) {
      self = .array(array)
    } else if let object = try? container.decode([String: AgentUIValue].self) {
      self = .object(object)
    } else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let v): try container.encode(v)
    case .number(let v): try container.encode(v)
    case .string(let v): try container.encode(v)
    case .array(let v): try container.encode(v)
    case .object(let v): try container.encode(v)
    }
  }

  var stringValue: String? {
    if case .string(let v) = self { return v }
    return nil
  }

  var boolValue: Bool? {
    if case .bool(let v) = self { return v }
    return nil
  }

  var numberValue: Double? {
    if case .number(let v) = self { return v }
    return nil
  }

  var intValue: Int? {
    numberValue.map { Int($0.rounded()) }
  }

  var arrayValue: [AgentUIValue]? {
    if case .array(let v) = self { return v }
    return nil
  }

  var objectValue: [String: AgentUIValue]? {
    if case .object(let v) = self { return v }
    return nil
  }

  subscript(key: String) -> AgentUIValue? {
    objectValue?[key]
  }

  var displayText: String {
    switch self {
    case .null: return "—"
    case .bool(let b): return b ? "Yes" : "No"
    case .number(let n):
      if n.rounded() == n, abs(n) < 1e15 {
        return String(Int(n))
      }
      return n.formatted(.number.precision(.fractionLength(0...2)))
    case .string(let s): return s
    case .array(let arr): return arr.map(\.displayText).joined(separator: ", ")
    case .object: return "{…}"
    }
  }
}

enum AgentUIPresentation: String, Codable, Hashable, Sendable {
  case inline
  case dialog
}

enum AgentUIElementType: String, Codable, CaseIterable, Hashable, Sendable {
  // Containers
  case stack = "Stack"
  case grid = "Grid"
  case card = "Card"
  case disclosure = "Disclosure"
  case tabs = "Tabs"
  case form = "Form"
  case sheet = "Sheet"
  case dialog = "Dialog"
  case overlay = "Overlay"
  // Controls
  case button = "Button"
  case textField = "TextField"
  case textEditor = "TextEditor"
  case toggle = "Toggle"
  case picker = "Picker"
  case slider = "Slider"
  case alert = "Alert"
  case confirmationDialog = "ConfirmationDialog"
  // Leaves
  case heading = "Heading"
  case text = "Text"
  case badge = "Badge"
  case stat = "Stat"
  case callout = "Callout"
  case keyValue = "KeyValue"
  case list = "List"
  case steps = "Steps"
  case table = "Table"
  case barChart = "BarChart"
  case columnChart = "ColumnChart"
  case lineChart = "LineChart"
  case progress = "Progress"
  case code = "Code"
  case divider = "Divider"
  case link = "Link"
  case image = "Image"
  case gallery = "Gallery"

  var isPresentation: Bool {
    switch self {
    case .sheet, .dialog, .overlay, .alert, .confirmationDialog: true
    default: false
    }
  }
}

struct AgentUIElement: Codable, Hashable, Sendable {
  let type: AgentUIElementType
  let props: [String: AgentUIValue]
  let children: [String]

  enum CodingKeys: String, CodingKey {
    case type, props, children
  }

  init(type: AgentUIElementType, props: [String: AgentUIValue] = [:], children: [String] = []) {
    self.type = type
    self.props = props
    self.children = children
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let rawType = try container.decode(String.self, forKey: .type)
    guard let parsed = AgentUIElementType(rawValue: rawType) else {
      throw AgentUISpecError.unknownElementType(rawType)
    }
    self.type = parsed
    self.props = (try? container.decodeIfPresent([String: AgentUIValue].self, forKey: .props)) ?? [:]
    self.children = (try? container.decodeIfPresent([String].self, forKey: .children)) ?? []
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(type.rawValue, forKey: .type)
    if !props.isEmpty { try container.encode(props, forKey: .props) }
    if !children.isEmpty { try container.encode(children, forKey: .children) }
  }
}

enum AgentUISpecError: LocalizedError, Equatable, Sendable {
  case missingRoot
  case rootNotFound(String)
  case tooManyElements(Int)
  case unknownElementType(String)
  case missingChild(parent: String, child: String)
  case duplicateOrCyclicChild(String)
  case invalidURL(String)

  var errorDescription: String? {
    switch self {
    case .missingRoot: "UI spec is missing a root element id."
    case .rootNotFound(let id): "UI spec root \"\(id)\" was not found in elements."
    case .tooManyElements(let count): "UI spec has \(count) elements (maximum is \(AgentUISpec.maxElements))."
    case .unknownElementType(let type): "Unknown UI element type \"\(type)\"."
    case .missingChild(let parent, let child): "Element \"\(parent)\" references missing child \"\(child)\"."
    case .duplicateOrCyclicChild(let id): "Element \"\(id)\" is referenced more than once or creates a cycle."
    case .invalidURL(let url): "Unsupported URL \"\(url)\"."
    }
  }
}

/// Flat json-render specification: `{ root, elements }`.
struct AgentUISpec: Codable, Hashable, Sendable {
  static let maxElements = 300

  let root: String
  let elements: [String: AgentUIElement]

  func validate() throws {
    guard !root.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw AgentUISpecError.missingRoot
    }
    guard elements.count <= Self.maxElements else {
      throw AgentUISpecError.tooManyElements(elements.count)
    }
    guard elements[root] != nil else {
      throw AgentUISpecError.rootNotFound(root)
    }

    var visited = Set<String>()
    func walk(_ id: String) throws {
      guard visited.insert(id).inserted else {
        throw AgentUISpecError.duplicateOrCyclicChild(id)
      }
      guard let element = elements[id] else { return }
      try validateElement(element)
      for child in element.children {
        guard elements[child] != nil else {
          throw AgentUISpecError.missingChild(parent: id, child: child)
        }
        try walk(child)
      }
    }

    try walk(root)

    // Presentation elements (Sheet/Dialog/Alert/ConfirmationDialog/Overlay) may live outside the root tree.
    for (id, element) in elements where element.type.isPresentation && !visited.contains(id) {
      try walk(id)
    }
  }

  private func validateElement(_ element: AgentUIElement) throws {
    switch element.type {
    case .link:
      if let raw = element.props["url"]?.stringValue,
         let url = URL(string: raw),
         let scheme = url.scheme?.lowercased(),
         scheme == "http" || scheme == "https" {
        return
      }
      throw AgentUISpecError.invalidURL(element.props["url"]?.stringValue ?? "")
    case .image:
      if let raw = element.props["url"]?.stringValue,
         let url = URL(string: raw),
         url.scheme?.lowercased() == "https" {
        return
      }
      throw AgentUISpecError.invalidURL(element.props["url"]?.stringValue ?? "")
    case .gallery:
      for item in element.props["images"]?.arrayValue ?? [] {
        guard let raw = item["url"]?.stringValue,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https" else {
          throw AgentUISpecError.invalidURL(item["url"]?.stringValue ?? "")
        }
      }
    default:
      break
    }
  }

  /// Collects all descendant input element IDs inside a subtree (used for form submit/reset scoping).
  func descendantIDs(from startID: String) -> [String] {
    var result: [String] = []
    var seen = Set<String>()
    func visit(_ id: String) {
      guard seen.insert(id).inserted, let element = elements[id] else { return }
      result.append(id)
      for child in element.children { visit(child) }
    }
    visit(startID)
    return result
  }
}

/// A validated UI card emitted by the `show_ui` tool and attached to an assistant turn.
struct AgentUICard: Codable, Identifiable, Hashable, Sendable {
  let id: UUID
  let title: String?
  let summary: String?
  let presentation: AgentUIPresentation
  let spec: AgentUISpec
  /// Set when the agent made this for the Insights dashboard. The card then offers to add it.
  var insightComponentID: String?

  init(
    id: UUID = UUID(),
    title: String? = nil,
    summary: String? = nil,
    presentation: AgentUIPresentation = .inline,
    spec: AgentUISpec,
    insightComponentID: String? = nil
  ) {
    self.id = id
    self.title = title
    self.summary = summary
    self.presentation = presentation
    self.spec = spec
    self.insightComponentID = insightComponentID
  }
}

enum AgentUIFormatter {
  static func format(_ value: AgentUIValue?, format: String?, currency: String? = nil) -> String {
    guard let value else { return "—" }
    if case .null = value { return "—" }
    let resolvedFormat = format?.lowercased() ?? "text"
    guard let number = value.numberValue else {
      return value.displayText
    }
    switch resolvedFormat {
    case "number":
      return number.formatted(.number.precision(.fractionLength(0...2)))
    case "money":
      let code = (currency?.isEmpty == false ? currency! : "USD")
      return number.formatted(.currency(code: code))
    case "percent":
      let pct = abs(number) <= 1.0 ? number : number / 100.0
      return pct.formatted(.percent.precision(.fractionLength(0...1)))
    case "bytes":
      return ByteCountFormatter.string(fromByteCount: Int64(number), countStyle: .file)
    case "duration":
      let total = Int(number.rounded())
      if total < 60 { return "\(total)s" }
      let mins = total / 60
      let secs = total % 60
      if mins < 60 { return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s" }
      let hrs = mins / 60
      let remMins = mins % 60
      return remMins == 0 ? "\(hrs)h" : "\(hrs)h \(remMins)m"
    default:
      return value.displayText
    }
  }
}
