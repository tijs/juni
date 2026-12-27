import Foundation

/// Per-session model visibility. Permission checks still belong to Toolkit.
struct ToolDiscovery {
  typealias Definition = (String, String, [String])
  enum Policy: String {
    case full, compact, brief, search, calculator, reader, files, core, automatic, hybrid, linked
    case feedback, guide, directory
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
    ![.full, .feedback, .compact, .brief, .automatic].contains(policy)
  }
  private var core: Set<String> {
    switch policy {
    case .calculator: ["repl"]
    case .reader: ["read_file"]
    case .files: ["list_files", "read_file"]
    case .core, .hybrid, .linked, .guide, .directory: ["list_files", "read_file", "write_file"]
    default: []
    }
  }

  func systemGuide(allowed: [Definition]) -> String {
    let hidden = allowed.map(\.0).filter { !core.contains($0) }
    guard !hidden.isEmpty else { return "" }
    switch policy {
    case .guide:
      let topics: [String: String] = [
        "search": "project search", "edit_file": "precise edits", "read_pdf": "PDF reading",
        "documents": "document comparison", "repl": "JavaScript calculations",
        "check_js": "saved JavaScript tests", "execute": "limited text commands",
        "web_search": "web search", "fetch": "public pages", "download": "downloads",
        "recall": "session history", "remember": "notes", "context": "budgets",
        "plan": "planning", "progress": "progress tracking", "spawn": "read-only helpers",
        "send": "team messages",
      ]
      let labels = hidden.compactMap { topics[$0] }
      guard !labels.isEmpty else { return "" }
      return " Searchable capabilities include " + labels.joined(separator: ", ") + "."
    case .directory:
      return " Searchable tool names (find before calling): " + hidden.joined(separator: ", ") + "."
    default: return ""
    }
  }

  func visible(_ allowed: [Definition]) -> [Definition] {
    if policy == .full || policy == .feedback { return allowed }
    if policy == .brief {
      return allowed.map { ($0.0, Self.brief[$0.0] ?? $0.1, $0.2) }
    }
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

  // Keep the command whitelist and preconditions that truncation loses.
  private static let brief: [String: String] = [
    "recall": "Search session history. Empty query for recent items.",
    "reopen": "Recall number to excerpt. Recheck current sources.",
    "check_js": "Run a Boolean test on a freshly read .js file in isolation. Reread after edits.",
    "remember": "Pin across turns. Six notes of 240 bytes each.",
    "forget": "Unpin, keeping history.",
    "context": "Show budgets and notes.",
    "plan": "Start newline-separated steps. Each needs a successful observation.",
    "progress": "Show, finish checked step, block with reason or resume before retry.",
    "spawn": "One read-only file check per child. Unique lowercase name. Waits for reply.",
    "discover": "List teammates and tasks.",
    "send": "Message teammate without granting access.",
    "ask": "Ask existing child and await reply.",
    "wait": "Collect incoming messages.",
    "list_files": "List directory (. for root).",
    "read_pdf": "Read PDF page from 1. Cite file and page.",
    "read_file": "Read UTF-8 file into REPL input.",
    "documents": "Search directory .txt files (. for root). Cite file:line. Repeat on revision.",
    "search": "Find literal project text (. for root).",
    "write_file": "Create UTF-8 or replace after reading. Prefer edits. $last uses full last result.",
    "edit_file": "Replace one unique exact match after read_file.",
    "web_search": "Public Bing links and snippets.",
    "fetch": "Public HTTP(S) text into REPL input. No redirects.",
    "download": "Public HTTP(S) to new file, 32 MiB max. Never execute.",
    "repl": "Persistent JavaScript. input is the previous result as text. lines holds rows. Last expression returned. No files, network or console.",
  ]

  mutating func didRead(_ path: String) {
    if policy == .linked && path.hasSuffix(".js") { disclosed.insert("check_js") }
  }

  func correction(_ raw: Object, offered: [Definition]) -> String? {
    guard policy == .feedback || policy == .directory, let function = raw["function"] as? Object,
      let name = function["name"] as? String,
      let match = offered.first(where: { name == $0.0 + "." + $0.0 })
    else { return nil }
    return "Nothing ran. Use the exact tool name \(match.0) without a prefix."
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
    // A broad query should not spend its three slots on the permanent tools.
    // Rank independently of earlier searches so repeated queries stay stable.
    let ranked = Self.ranked(query, allowed: allowed)
    let exact = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    let candidates = ranked.filter { !core.contains($0) || $0 == exact }
    let hits = (candidates.isEmpty ? ranked : candidates).prefix(3)
    guard !hits.isEmpty else { return "No matching tools. Try a different capability description." }
    disclosed.formUnion(hits)
    return "Available now: " + hits.joined(separator: ", ")
  }
}
