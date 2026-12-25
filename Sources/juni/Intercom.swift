import Foundation

/// A team belongs to a single project session. Jobs are pumped serially by
/// the parent. There are no background model requests or detached agents.
struct Intercom: Codable {
  struct Member: Codable {
    let name: String
    let path: String
    let task: String
    var state: String
    var answer: String?
  }
  struct Message: Codable {
    let id: Int
    let from: String
    let to: String
    let text: String
    let replyTo: Int?
    let sent: Date
    var delivered: Bool
    var description: String {
      "#\(id) \(sent.ISO8601Format()) \(from) → \(to) \(delivered ? "delivered":"queued")\(replyTo.map{" reply to #\($0)"} ?? ""): \(text)"
    }
  }
  private(set) var members = [Member]()
  private(set) var log = [Message]()
  private var names: Set<String> { Set(members.map(\.name)).union(["parent"]) }
  var directory: String {
    (["parent — coordinator"] + members.map { "\($0.name) (\($0.state)): \($0.task)" }).joined(
      separator: "\n")
  }

  mutating func add(_ name: String, path: String, task: String) throws {
    guard members.count < 3, !names.contains(name), (1...24).contains(name.utf8.count),
      name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
      !task.isEmpty, task.utf8.count <= 480
    else { throw Failure("Use up to three distinct lowercase worker names and a short task.") }
    _ = try ProjectFiles.components(path)
    members.append(Member(name: name, path: path, task: task, state: "ready"))
  }

  @discardableResult mutating func send(
    _ text: String, from: String, to: String, replyTo: Int? = nil
  ) throws -> Int {
    guard names.contains(from), names.contains(to), from != to,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 1200,
      log.count < 48
    else {
      throw Failure("Unknown teammate, invalid message or team message limit reached.")
    }
    if let replyTo {
      guard
        log.contains(where: { $0.id == replyTo && $0.from == to && $0.to == from && $0.delivered }),
        !log.contains(where: { $0.replyTo == replyTo })
      else { throw Failure("No matching unanswered request.") }
    }
    if let same = log.first(where: {
      !$0.delivered && $0.from == from && $0.to == to && $0.text == text && $0.replyTo == replyTo
    }) {
      return same.id
    }
    let id = log.count + 1
    log.append(
      Message(
        id: id, from: from, to: to, text: text, replyTo: replyTo, sent: Date(), delivered: false))
    return id
  }
  mutating func receive(_ name: String) -> [Message] {
    var items = [Message]()
    for i in log.indices where log[i].to == name && !log[i].delivered {
      log[i].delivered = true
      items.append(log[i])
    }
    return items
  }

  mutating func start(_ name: String) throws -> (Member, [Message]) {
    guard let i = members.firstIndex(where: { $0.name == name }), members[i].state != "working"
    else {
      throw Failure("Worker missing or busy.")
    }
    let items = receive(name)
    guard !items.isEmpty else { throw Failure("No new request for this worker.") }
    members[i].state = "working"
    return (members[i], items)
  }

  mutating func finish(_ name: String, answer: String?, request: Int) throws {
    guard let i = members.firstIndex(where: { $0.name == name }), members[i].state == "working"
    else {
      throw Failure("Worker is no longer active.")
    }
    guard let answer else {
      members[i].state = "interrupted"
      return
    }
    let text = SessionMemory.bounded(answer, 1200)
    try send(text, from: name, to: "parent", replyTo: request)
    members[i].answer = text
    members[i].state = "finished"
  }
}

/// One allowance covers the parent and every delegated generation in a turn.
@MainActor final class TurnAllowance {
  private(set) var requests = 0
  private(set) var actions = 0
  private(set) var tokens = 0
  private(set) var inputTokens = 0
  private(set) var missingUsage = 0
  private let end = ContinuousClock.now.advanced(by: .seconds(1500))
  func request() throws {
    guard ContinuousClock.now < end, requests < 32, tokens <= 24576 - 2048 else {
      throw Failure("Shared generation budget reached.")
    }
    requests += 1
  }
  func checkDeadline() throws {
    guard ContinuousClock.now < end else { throw Failure("Task time limit reached.") }
  }
  func action() throws {
    guard ContinuousClock.now < end, actions < 36 else {
      throw Failure("Shared action budget reached.")
    }
    actions += 1
  }
  func charge(_ reply: Reply) {
    if reply.usage["prompt_tokens"] as? Int == nil
      || reply.usage["completion_tokens"] as? Int == nil
    {
      missingUsage += 1
    }
    inputTokens += min(8192, max(0, reply.usage["prompt_tokens"] as? Int ?? 0))
    tokens += min(2048, max(0, reply.usage["completion_tokens"] as? Int ?? 2048))
  }
}
