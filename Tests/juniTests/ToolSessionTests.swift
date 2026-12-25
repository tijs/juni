import Foundation
import Testing

@testable import juni

private func tool(_ id: String, _ name: String, _ args: [String: String]) throws -> Object {
  [
    "type": "function", "id": id,
    "function": [
      "name": name, "arguments": String(decoding: try JSONEncoder().encode(args), as: UTF8.self),
    ],
  ]
}

@MainActor @Test func contextCompactionKeepsCurrentToolGroups() throws {
  let messages: [Object] = [
    ["role": "system"], ["role": "user", "content": "old"], ["role": "assistant"],
    ["role": "tool"], ["role": "assistant"], ["role": "user", "content": "current"],
    ["role": "assistant"], ["role": "tool"], ["role": "tool"],
  ]
  let short = try #require(Agent.shorterHistory(messages))
  #expect(
    short.compactMap { $0["role"] as? String } == ["system", "user", "assistant", "tool", "tool"])
  #expect(short[1]["content"] as? String == "current")
  #expect(Agent.shorterHistory(short) == nil)
}

@MainActor @Test func cancelledGroupDoesNotRunOrLeakPendingActions() async throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let agent = try Agent(toolkit: Toolkit(root))
  let calls = try ["a", "b"].map { try tool($0, "write_file", ["path": $0, "content": "hello"]) }
  agent.approve = { _ in
    withUnsafeCurrentTask { $0?.cancel() }
    return false
  }
  let interrupted = Task { @MainActor in
    try await agent.perform(calls[0], assistant: ["role": "assistant", "tool_calls": calls])
  }
  await #expect(throws: CancellationError.self) { try await interrupted.value }
  try agent.interruptTools()
  #expect(agent.history.compactMap { $0["tool_call_id"] as? String } == ["a", "b"])
  #expect(try ProjectFiles(root).list(".").isEmpty)
}

@MainActor @Test func requiresApprovalForEveryCallAndScopedDefinitions() async throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let agent = try Agent(toolkit: Toolkit(root))
  let calls = try ["a", "b"].map { try tool($0, "write_file", ["path": $0, "content": "hello"]) }
  var asked = [String]()
  agent.approve = { call in
    asked.append(call.id)
    return false
  }
  try await agent.perform(calls[0], assistant: ["role": "assistant", "tool_calls": calls])
  #expect(asked == ["a"])
  #expect(try ProjectFiles(root).list(".").isEmpty)
  let program = try tool("p", "repl", ["code": "1+1"])
  #expect(throws: Failure.self) { try Call(program) }
  #expect(throws: Failure.self) {
    try Call(tool("t", "run_tests", [:]), definitions: Toolkit.definitions)
  }
}

@MainActor @Test func replacementRequiresAnUnchangedReadAndShowsActualContent() async throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let toolkit = try Toolkit(root)
  let target = root.appendingPathComponent("paper.txt")
  try Data("draft".utf8).write(to: target)
  let read = try Call(
    tool("r", "read_file", ["path": "paper.txt"]), definitions: Toolkit.definitions)
  let write = try Call(
    tool("w", "write_file", ["path": "paper.txt", "content": "$last"]),
    definitions: Toolkit.definitions)
  #expect(toolkit.permission(write).title.contains("create only"))
  _ = try await toolkit.perform(read) { _ in true }
  #expect(toolkit.permission(write).input["content"] == "draft")
  #expect(toolkit.permission(write).title.contains("replace if unchanged"))
  try Data("revision".utf8).write(to: target)
  await #expect(throws: Failure.self) { try await toolkit.perform(write) { _ in true } }
  #expect(try String(contentsOf: target, encoding: .utf8) == "revision")
}

@MainActor @Test func aFailedOrDeniedReadNeverCopiesAnEarlierResult() async throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let toolkit = try Toolkit(root)
  try Data("prior".utf8).write(to: root.appendingPathComponent("first"))
  func action(_ name: String, _ args: [String: String]) throws -> Call {
    try Call(tool("test", name, args), definitions: Toolkit.definitions)
  }
  let read = try action("read_file", ["path": "first"])
  let missing = try action("read_file", ["path": "missing"])
  let write = try action("write_file", ["path": "out", "content": "$last"])
  let filter = try action("execute", ["command": "wc", "input": "$last"])
  for allow in [true, false] {
    toolkit.startTurn()
    _ = try await toolkit.perform(read) { _ in true }
    #expect(toolkit.permission(filter).input["input"] == "prior")
    await #expect(throws: Failure.self) { try await toolkit.perform(missing) { _ in allow } }
    for call in [filter, write] {
      await #expect(throws: Failure.self) {
        try await toolkit.perform(call) { _ in
          Issue.record("No reusable input")
          return true
        }
      }
    }
    #expect(try ProjectFiles(root).list(".") == ["first"])
  }
}

@MainActor @Test func balancedInteractiveLookupChecksCurrentSources() async throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let toolkit = try Toolkit(root)
  let a = root.appendingPathComponent("amber.txt")
  try Data("Amber\nEUR 990 includes flooring".utf8).write(to: a)
  try Data("Oak\nEUR 950 includes flooring".utf8).write(to: root.appendingPathComponent("oak.txt"))
  try Data("do not include".utf8).write(to: root.appendingPathComponent("notes.csv"))
  let call = try Call(
    tool("lookup", "documents", ["path": ".", "query": "Compare flooring and EUR totals"]),
    definitions: Toolkit.definitions)
  let first = try await toolkit.perform(call) { _ in true }
  #expect(first.contains("[amber.txt:2] EUR 990 includes flooring"))
  #expect(first.contains("[oak.txt:2] EUR 950 includes flooring"))
  #expect(!first.contains("do not include"))
  try Data("Amber\nEUR 900 excludes flooring".utf8).write(to: a)
  let second = try await toolkit.perform(call) { _ in true }
  #expect(second.contains("Changed since previous check: amber.txt"))
  #expect(second.contains("[amber.txt:2] EUR 900 excludes flooring"))
  #expect(!second.contains("990"))
}
