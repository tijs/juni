import Foundation

/// A short ordered plan. Each step depends on the preceding one. A blocked
/// or interrupted step stays on the board until the user lets work resume.
struct WorkPlan: Codable {
  struct Step: Codable {
    let title: String
    var receipt: String?
  }
  let objective: String
  private(set) var steps: [Step]
  private(set) var blocker: String?
  var current: Int? { steps.firstIndex { $0.receipt == nil } }

  init(objective: String, lines: String) throws {
    let items = lines.split(whereSeparator: \.isNewline).map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    guard !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      objective.utf8.count <= 300, (1...8).contains(items.count),
      items.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 150 })
    else { throw Failure("Give a short objective and one to eight steps, one per line.") }
    self.objective = objective
    self.steps = items.map { Step(title: $0) }
  }

  mutating func block(_ reason: String) {
    guard current != nil else { return }
    blocker = SessionMemory.bounded(reason, 220)
  }

  mutating func resume() { blocker = nil }

  mutating func finish(_ receipt: String?) throws {
    guard let i = current, blocker == nil, let receipt, !receipt.isEmpty else {
      throw Failure(
        "Resume blocked work first, then obtain a successful observation or check for this step.")
    }
    steps[i].receipt = SessionMemory.bounded(receipt, 300)
  }

  var summary: String {
    var lines = [objective]
    for (i, step) in steps.enumerated() {
      let state =
        step.receipt.map { "observed: " + $0 }
        ?? (i == current ? blocker.map { "blocked: " + $0 } ?? "in progress" : "waiting")
      lines.append("\(i+1). \(step.title) [\(state)]")
    }
    return lines.joined(separator: "\n")
  }

  var update: Object {
    let entries: [Object] = steps.enumerated().map { i, step in
      let status =
        step.receipt != nil
        ? "completed" : (current == i && blocker == nil ? "in_progress" : "pending")
      let note = i == current ? blocker.map { " (blocked: " + $0 + ")" } ?? "" : ""
      return ["content": step.title + note, "priority": "medium", "status": status]
    }
    return ["sessionUpdate": "plan", "entries": entries]
  }
}
