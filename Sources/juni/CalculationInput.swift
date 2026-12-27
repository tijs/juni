import Foundation

/// The released policy chains each observation into the next call. The study also
/// tests preserving the last non-REPL result during consecutive calculations.
/// Neither policy changes the meaning of $last for a write or command.
struct CalculationInput {
  enum Policy: String { case previous, explain, stable, example, combined }
  let policy: Policy
  private(set) var value: String?

  private(set) var last: String?

  init(_ policy: Policy = .previous) {
    self.policy = policy
  }

  mutating func record(tool: String, result: String?) {
    if policy == .combined {
      last = tool == "repl" ? result : nil
      if tool != "repl" { value = result }
    } else if tool != "repl" || policy != .stable {
      value = result
    }
  }

  mutating func clear() {
    value = nil
    last = nil
  }

  var lastBinding: String? {
    policy == .combined ? (last ?? "") : nil
  }

  func describe(_ tools: [ToolDiscovery.Definition]) -> [ToolDiscovery.Definition] {
    guard policy != .previous else { return tools }
    return tools.map { name, description, fields in
      guard name == "repl" else { return (name, description, fields) }
      if policy == .example {
        let example = " Save rows before returning a result. For example: var rows = lines.slice(1).map(s => s.split(',')); rows.length. Reuse rows for later calculations on that file."
        return (name, description + example, fields)
      }
      let input =
        policy == .stable
        ? "input and lines keep the last non-REPL result across calculations. Read again for changes."
        : "Each result replaces input and lines. Save rows in a variable before calculating for reuse."
      let help = policy == .combined
        ? "input and lines keep the last non-REPL result across calculations. Read again for changes. last is the previous calculation as text (initially empty). Use Number(last) for arithmetic."
        : input
      let text = description.replacingOccurrences(
        of: "input is the previous result as text.", with: help)
      return (name, text == description ? description + " " + help : text, fields)
    }
  }
}
