import Foundation
import Testing

@testable import juni

func fixture() throws -> Workspace {
  let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
      "Fixtures/Windows")
  let parent = FileManager.default.temporaryDirectory
  let path = parent.appendingPathComponent(UUID().uuidString)
  try FileManager.default.copyItem(at: source, to: path)
  return try Workspace(directory: path, parent: parent)
}

@Test func sandboxedVisibleChecks() async throws {
  let workspace = try fixture()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  let report = try await workspace.test()
  #expect(report.contains("FAIL Clock.minute(-1) should be 1439"))
  #expect(report.contains("FAIL 30 is inside"))
}

@Test func refusesEscapesAndTestChanges() throws {
  let workspace = try fixture()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  #expect(throws: Failure.self) { try workspace.read("../secret") }
  let call = try Call([
    "id": "1",
    "function": [
      "name": "write_file", "arguments": "{\"path\":\"\(Workspace.tests)\",\"content\":\"\"}",
    ],
  ])
  #expect(throws: Failure.self) { try workspace.replacement(call) }
  let url = workspace.root.appendingPathComponent(Workspace.sources[0])
  try FileManager.default.removeItem(at: url)
  try FileManager.default.createSymbolicLink(
    at: url, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
  #expect(throws: Failure.self) { try workspace.read(Workspace.sources[0]) }
}

private func editCall() -> Object {
  [
    "id": "edit-1", "type": "function",
    "function": [
      "name": "edit_file",
      "arguments":
        #"{"path":"Sources/Windows/Clock.swift","old":"offset % 1440","replacement":"(offset % 1440 + 1440) % 1440"}"#,
    ],
  ]
}

@MainActor @Test func lostAcknowledgementDoesNotRepeatEdit() async throws {
  let workspace = try fixture()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  let file = workspace.root.appendingPathComponent("session.json")
  let call = editCall()
  var writes = 0
  do {
    let agent = try Agent(workspace: workspace, journal: file)
    agent.approve = { _ in true }
    agent.afterWrite = {
      writes += 1
      throw Failure("Lost acknowledgement")
    }
    do {
      try await agent.perform(call, assistant: ["role": "assistant", "tool_calls": [call]])
      Issue.record("Expected interruption")
    } catch { #expect(error.localizedDescription == "Lost acknowledgement") }
  }
  let source = workspace.root.appendingPathComponent(Workspace.sources[0])
  let inode =
    try FileManager.default.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber
  for _ in 0..<2 {
    let restored = try Agent(workspace: workspace, journal: file, resume: true)
    #expect(restored.history.last?["tool_call_id"] as? String == "edit-1")
    #expect(restored.history.count == 3)
    let current =
      try FileManager.default.attributesOfItem(atPath: source.path)[.systemFileNumber] as? NSNumber
    #expect(current == inode)
  }
  #expect(writes == 1)
  try "external change".write(to: source, atomically: true, encoding: .utf8)
  #expect(throws: Failure.self) { try Agent(workspace: workspace, journal: file, resume: true) }
}

@MainActor @Test func deniedEditLeavesWorkspaceAlone() async throws {
  let workspace = try fixture()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  let revision = try workspace.revision()
  let agent = try Agent(workspace: workspace, journal: workspace.root.appendingPathComponent("log"))
  let call = editCall()
  do {
    try await agent.perform(call, assistant: ["role": "assistant", "tool_calls": [call]])
    Issue.record("Denied edit succeeded")
  } catch { #expect(error.localizedDescription.contains("Permission denied")) }
  #expect(try workspace.revision() == revision)
  #expect(agent.history.last?["content"] as? String == "Permission denied")
}

@MainActor @Test func batchReadsReturnOneResultPerCall() async throws {
  let workspace = try fixture()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  let agent = try Agent(workspace: workspace, journal: workspace.root.appendingPathComponent("log"))
  let calls: [Object] = Workspace.files.map { path in
    ["id": path, "function": ["name": "read_file", "arguments": "{\"path\":\"\(path)\"}"]]
  }
  try await agent.perform(calls[0], assistant: ["role": "assistant", "tool_calls": calls])
  #expect(agent.history.compactMap { $0["tool_call_id"] as? String } == Workspace.files)
}

@MainActor @Test func interruptedBatchSkipsUnstartedCallsOnRepeatedLoad() async throws {
  let workspace = try fixture()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  let file = workspace.root.appendingPathComponent("batch.json")
  let first = editCall()
  let second: Object = [
    "id": "edit-2",
    "function": [
      "name": "write_file",
      "arguments": #"{"path":"Sources/Windows/Window.swift","content":"unexpected"}"#,
    ],
  ]
  let original = try workspace.revision()
  do {
    let agent = try Agent(workspace: workspace, journal: file)
    agent.approve = { _ in true }
    agent.afterWrite = { throw Failure("Stop after first write") }
    do {
      try await agent.perform(
        first, assistant: ["role": "assistant", "tool_calls": [first, second]])
      Issue.record("Expected interruption")
    } catch { #expect(error.localizedDescription == "Stop after first write") }
  }
  let edited = try workspace.revision()
  #expect(edited[Workspace.sources[0]] != original[Workspace.sources[0]])
  #expect(edited[Workspace.sources[1]] == original[Workspace.sources[1]])
  for _ in 0..<2 {
    let agent = try Agent(workspace: workspace, journal: file, resume: true)
    #expect(agent.history.compactMap { $0["tool_call_id"] as? String } == ["edit-1", "edit-2"])
    #expect(agent.history.last?["content"] as? String == "Skipped due to interruption")
    #expect(try workspace.revision() == edited)
  }
}

@MainActor @Test func concurrentLoadIsRefusedWhileSessionIsOwned() throws {
  let workspace = try fixture()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  let file = workspace.root.appendingPathComponent("lease.json")
  let owner = try Agent(workspace: workspace, journal: file)
  try withExtendedLifetime(owner) {
    do {
      _ = try Agent(workspace: workspace, journal: file, resume: true)
      Issue.record("Second agent acquired an active session")
    } catch let failure as Failure { #expect(failure.message == "Session in use") }
  }
}

@MainActor @Test func changedTestsWhileAwaitingPermissionBlockWriteAndResume() async throws {
  let workspace = try fixture()
  defer { try? FileManager.default.removeItem(at: workspace.root) }
  let file = workspace.root.appendingPathComponent("stale.json")
  let source = try workspace.read(Workspace.sources[0])
  let tests = workspace.root.appendingPathComponent(Workspace.tests)
  do {
    let agent = try Agent(workspace: workspace, journal: file)
    agent.approve = { _ in
      do {
        try "changed".write(to: tests, atomically: true, encoding: .utf8)
        return true
      } catch {
        Issue.record(error)
        return false
      }
    }
    let call = editCall()
    do {
      try await agent.perform(call, assistant: ["role": "assistant", "tool_calls": [call]])
      Issue.record("Edited stale fixture")
    } catch { #expect(error.localizedDescription == "Fixture changed during turn") }
  }
  #expect(throws: Failure.self) { try Agent(workspace: workspace, journal: file, resume: true) }
  #expect(try workspace.read(Workspace.sources[0]) == source)
  #expect(try workspace.read(Workspace.tests) == "changed")
}
