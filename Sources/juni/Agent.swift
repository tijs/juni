import Foundation

@MainActor
final class Agent {
  private let benchmark: Benchmark?
  private var review = FirstPassReview()
  let workspace: Workspace?
  let journal: URL?
  private(set) var history: [Object] = []
  private var revision: [String: String] = [:]
  private var pending: Object?
  private var remaining: [Object] = []
  private var started = Date()
  private var lease: FileHandle?
  var update: (Object) -> Void = { _ in }
  var approve: (Call) async -> Bool = { _ in false }
  var afterWrite: () throws -> Void = {}

  init(benchmark: Benchmark, system: String) {
    self.benchmark = benchmark
    workspace = nil
    journal = nil
    history = [["role": "system", "content": system]]
  }

  init(workspace: Workspace? = nil, journal: URL? = nil, resume: Bool = false) throws {
    self.benchmark = nil
    self.workspace = workspace
    self.journal = journal
    guard let workspace, let journal else { return }
    let fm = FileManager.default
    try fm.createDirectory(
      at: journal.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let fd = open(journal.path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Failure("Cannot open session lock") }
    lease = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Session in use") }
    if resume {
      guard
        let state = try JSONSerialization.jsonObject(with: Data(contentsOf: journal)) as? Object,
        state["workspace"] as? String == workspace.root.path,
        let messages = state["messages"] as? [Object],
        let saved = state["revision"] as? [String: String]
      else { throw Failure("Wrong workspace or corrupt session") }
      history = messages
      revision = saved
      pending = state["pending"] as? Object
      remaining = state["remaining"] as? [Object] ?? []
      try reconcile()
    } else {
      guard !fm.fileExists(atPath: journal.path) else { throw Failure("Session already exists") }
      revision = try workspace.revision()
      history = [
        [
          "role": "system",
          "content":
            "You are Juni, a coding agent. Use the provided tools to solve the task. Only the two source files are editable. Verify changes with run_tests. Files: "
            + Workspace.files.joined(separator: ", "),
        ]
      ]
      try checkpoint()
      try record(
        "start",
        [
          "revision": revision, "model": "majorana-1", "mei": "1.2.11", "context": 8192,
          "reserve": 2048, "effort": "low", "temperature": 0, "tools": Call.schemas,
          "system": history,
        ])
    }
  }

  private func record(_ event: String, _ details: Object = [:]) throws {
    if let benchmark {
      var row = details
      row["event"] = event
      row["elapsed"] = Date().timeIntervalSince(started)
      try benchmark.emit(row)
      return
    }
    guard let journal else { return }
    var entry = details
    entry["event"] = event
    entry["time"] = Date().timeIntervalSince1970
    entry["elapsed"] = Date().timeIntervalSince(started)
    var data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
    data.append(10)
    let fd = open(journal.path + ".jsonl", O_CREAT | O_APPEND | O_WRONLY | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Failure("Cannot open trace") }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try file.write(contentsOf: data)
    try file.synchronize()
  }

  private func checkpoint() throws {
    guard let workspace, let journal else { return }
    var state: Object = [
      "workspace": workspace.root.path, "messages": history, "revision": revision,
    ]
    state["pending"] = pending
    state["remaining"] = remaining
    try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]).write(
      to: journal, options: .atomic)
  }

  private func reconcile() throws {
    guard let workspace else { return }
    let actual = try workspace.revision()
    if let pending, let expected = pending["expected"] as? [String: String], actual == expected {
      revision = actual
      try finishCall("Edit already applied. Verified file hashes on resume.", success: true)
    } else if actual != revision {
      throw Failure("Fixture changed outside Juni. Inspect the diff before resuming.")
    } else if pending != nil {
      try finishCall(
        "Interrupted before acknowledgement. Inspect files before retrying.", success: false)
    }
    while !remaining.isEmpty {
      pending = remaining.removeFirst()
      try finishCall("Skipped due to interruption", success: false)
    }
  }

  private func finishCall(_ output: String, success: Bool) throws {
    guard let raw = pending, let id = raw["id"] as? String else { throw Failure("Missing tool ID") }
    history.append(["role": "tool", "tool_call_id": id, "content": output])
    pending = nil
    try checkpoint()
    try record(
      "observation", ["id": id, "success": success, "output": output, "revision": revision])
    update([
      "sessionUpdate": "tool_call_update", "toolCallId": id,
      "status": success ? "completed" : "failed",
      "content": [["type": "content", "content": ["type": "text", "text": output]]],
    ])
  }

  func perform(_ raw: Object, assistant: Object) async throws {
    let calls = assistant["tool_calls"] as? [Object] ?? [raw]
    let ids = calls.compactMap { $0["id"] as? String }
    guard !calls.isEmpty, calls.count <= 16, Set(ids).count == calls.count,
      !ids.contains(""), ids.first == raw["id"] as? String
    else { throw Failure("Invalid tool call IDs") }
    history.append(assistant)
    remaining = calls
    while !remaining.isEmpty {
      try Task.checkCancellation()
      try await performNext(remaining.removeFirst())
    }
  }

  private func performNext(_ raw: Object) async throws {
    guard let id = raw["id"] as? String, !id.isEmpty else {
      throw Failure("No tool workspace or ID")
    }
    pending = raw
    try checkpoint()
    try record("call", ["call": raw])
    let call: Call
    do { call = try Call(raw) } catch {
      try finishCall(error.localizedDescription, success: false)
      return
    }
    update([
      "sessionUpdate": "tool_call", "toolCallId": id, "title": call.title, "kind": call.kind,
      "status": "pending", "rawInput": call.args,
    ])
    if let benchmark {
      let result = try await benchmark.apply(call)
      let value = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? Object
      var observation = result
      if benchmark.reviewAfterPass,
        let reminder = review.reminder(tool: call.name, result: value ?? [:])
      {
        try record("review", ["id": id, "text": reminder])
        observation += "\n" + reminder
      }
      try finishCall(
        observation, success: value?["error"] == nil && value?["passed"] as? Bool != false)
      return
    }
    guard let workspace else { throw Failure("No tool workspace") }
    if call.kind != "read" {
      let allowed = await approve(call)
      try Task.checkCancellation()
      guard allowed else {
        try finishCall("Permission denied", success: false)
        throw Failure("Permission denied for " + call.title)
      }
    }
    try Task.checkCancellation()
    guard try workspace.revision() == revision else { throw Failure("Fixture changed during turn") }
    update(["sessionUpdate": "tool_call_update", "toolCallId": id, "status": "in_progress"])
    switch call.name {
    case "read_file":
      do {
        let content = try workspace.read(call.args["path"] ?? "")
        try finishCall(content, success: true)
      } catch let error as Failure { try finishCall(error.message, success: false) }
    case "run_tests":
      let output = try await workspace.test()
      try finishCall(output, success: output.hasPrefix("test exit 0\n"))
    default:
      let path: String
      let content: String
      do { (path, content) = try workspace.replacement(call) } catch let error as Failure {
        try finishCall(error.message, success: false)
        return
      }
      var expected = revision
      expected[path] = digest(Data(content.utf8))
      pending?["expected"] = expected
      try checkpoint()
      try Task.checkCancellation()
      try Data(content.utf8).write(
        to: workspace.root.appendingPathComponent(path), options: .atomic)
      try afterWrite()
      guard try workspace.revision() == expected else { throw Failure("Write verification failed") }
      revision = expected
      try finishCall("Updated " + path, success: true)
    }
  }

  func turn(_ prompt: String) async throws -> String {
    started = Date()
    try reconcile()
    history.append(["role": "user", "content": prompt])
    try checkpoint()
    try record("prompt", ["text": prompt])
    do {
      for _ in 0..<20 {
        try Task.checkCancellation()
        let reply = try await Mei.stream(
          messages: history, tools: workspace == nil && benchmark == nil ? [] : Call.schemas,
          benchmark: benchmark
        ) { text in
          self.update([
            "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": text],
          ])
        }
        try Task.checkCancellation()
        let calls = reply.calls.sorted { $0.key < $1.key }.map(\.value)
        try record(
          "reply",
          [
            "finish": reply.finish ?? "unknown", "usage": reply.usage, "content": reply.content,
            "calls": calls,
          ])
        if reply.finish == "length" { return "max_tokens" }
        var assistant: Object = ["role": "assistant", "content": reply.content]
        if reply.finish == "tool_calls" {
          guard !calls.isEmpty else { throw Failure("Missing tool calls") }
          assistant["tool_calls"] = calls
          try await perform(calls[0], assistant: assistant)
        } else {
          guard reply.finish == "stop", calls.isEmpty, !reply.content.isEmpty else {
            throw Failure("Incomplete response")
          }
          history.append(assistant)
          try checkpoint()
          return "end_turn"
        }
      }
      throw Failure("Turn limit reached")
    } catch {
      try record("error", ["reason": Task.isCancelled ? "cancelled" : error.localizedDescription])
      throw error
    }
  }
}
