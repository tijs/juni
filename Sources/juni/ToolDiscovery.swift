import Foundation

/// Per-session model visibility. Permission checks still belong to Toolkit.
struct ToolDiscovery {
  typealias Definition = (String, String, [String])
  enum Policy: String {
    case full, compact, search, calculator, reader, files, core, automatic, hybrid
  }
  static let lookup: Definition = (
    "tool_search",
    "Find tools by capability, e.g. read a local file or calculate. Matching tools become usable next message. Refine the query if needed.",
    ["query"]
  )
  let policy: Policy
  let resetEachTurn: Bool
  private(set) var disclosed = Set<String>()

  init(policy: Policy = .full, resetEachTurn: Bool = false) {
    self.policy = policy
    self.resetEachTurn = resetEachTurn
  }

  var canSearch: Bool {
    ![.full, .compact, .automatic].contains(policy)
  }
  private var core: Set<String> {
    switch policy {
    case .calculator: ["repl"]
    case .reader: ["read_file"]
    case .files: ["list_files", "read_file"]
    case .core, .hybrid: ["list_files", "read_file", "write_file"]
    default: []
    }
  }

  func visible(_ allowed: [Definition]) -> [Definition] {
    if policy == .full { return allowed }
    if policy == .compact {
      return allowed.map { name, description, fields in
        let first =
          description.range(of: ". ").map { String(description[..<$0.lowerBound]) } ?? description
        return (name, first, fields)
      }
    }
    let names = core.union(disclosed)
    return allowed.filter { names.contains($0.0) } + (canSearch ? [Self.lookup] : [])
  }

  private static let synonyms: [String: String] = [
    "read_file": "open inspect contents local file text csv load view source",
    "list_files": "directory folder browse enumerate locate filenames ls",
    "search": "locate grep phrase contains mentions find project files",
    "documents": "compare quotes citations multiple prices evidence offers references",
    "write_file": "save output create new file report write",
    "edit_file": "update change replace modify correct fix existing",
    "repl": "compute count calculate arithmetic sum totals data filter javascript parse csv",
    "check_js": "validate test javascript verify function code saved",
    "spawn": "delegate independently helpers children subagents parallel",
    "plan": "organize track tasks steps planning",
    "progress": "track steps status finish",
    "recall": "previous past memory earlier history",
    "reopen": "history full excerpt",
    "web_search": "internet online browse public web",
    "fetch": "url internet page website",
    "execute": "command sort lines shell",
  ]
  private static func words(_ input: String) -> Set<String> {
    Set(
      input.lowercased().split { !$0.isLetter && !$0.isNumber }
        .map(String.init).filter { $0.count > 1 }
    )
    .subtracting([
      "the", "an", "and", "in", "to", "for", "of", "by", "on", "or", "with", "that", "is", "use",
      "only", "this", "as", "from", "it", "tool", "tools", "just", "you", "me", "txt",
    ])
  }

  static func ranked(_ query: String, allowed: [Definition]) -> [String] {
    let terms = words(query)
    var matches: [(String, Int)] = []
    for (name, description, _) in allowed {
      let exact = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == name
      let score =
        (exact ? 100 : 0) + words(name).intersection(terms).count * 6
        + words(synonyms[name] ?? "").intersection(terms).count * 3
        + words(description).intersection(terms).count
      if score > 0 { matches.append((name, score)) }
    }
    return matches.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }.map { $0.0 }
  }

  mutating func begin(_ prompt: String, allowed: [Definition]) {
    if resetEachTurn { disclosed.removeAll() }
    if policy == .automatic || policy == .hybrid {
      disclosed.formUnion(Self.ranked(prompt, allowed: allowed).prefix(4))
    }
  }

  mutating func search(_ query: String, allowed: [Definition]) throws -> String {
    guard canSearch, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      query.utf8.count <= 256
    else { throw Failure("Give a short capability query.") }
    let hits = Self.ranked(query, allowed: allowed).prefix(3)
    guard !hits.isEmpty else { return "No matching tools. Try a different capability description." }
    disclosed.formUnion(hits)
    return "Available now: " + hits.joined(separator: ", ")
  }
}
