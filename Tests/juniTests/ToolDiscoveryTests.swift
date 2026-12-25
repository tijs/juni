import Foundation
import Testing

@testable import juni

@MainActor @Test func initialToolsAndScopes() throws {
  let all = Toolkit.definitions
  #expect(ToolDiscovery().visible(all).map(\.0) == all.map(\.0))
  var search = ToolDiscovery(policy: .search)
  #expect(search.visible(all).map(\.0) == ["tool_search"])
  let readOnly = all.filter { $0.0 == "read_file" }
  #expect(throws: Failure.self) { try search.search("", allowed: all) }
  _ = try search.search("zyxwv", allowed: all)
  #expect(search.disclosed.isEmpty)
  _ = try search.search("write_file", allowed: all)
  #expect(search.disclosed.contains("write_file"))
  #expect(!search.visible(readOnly).map(\.0).contains("write_file"))
  let prior = search.disclosed
  _ = try search.search("write_file", allowed: all)
  #expect(prior == search.disclosed)
  search.begin("new", allowed: all)
  #expect(search.disclosed == prior)
  var reset = ToolDiscovery(policy: .calculator, resetEachTurn: true)
  _ = try reset.search("read a project file", allowed: all)
  #expect(reset.disclosed.contains("read_file"))
  reset.begin("new", allowed: all)
  #expect(reset.visible(all).map(\.0) == ["repl", "tool_search"])
}

@MainActor @Test func disclosureRequiresLaterInferenceAndPermission() async throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let toolkit = try Toolkit(root, discovery: ToolDiscovery(policy: .search))
  let agent = Agent(toolkit: toolkit)
  let search: Object = [
    "id": "a", "function": ["name": "tool_search", "arguments": #"{"query":"write_file"}"#],
  ]
  let save: Object = [
    "id": "b",
    "function": ["name": "write_file", "arguments": #"{"path":"new.txt","content":"ok"}"#],
  ]
  var names: [String] = []
  agent.approve = { call in
    names.append(call.name)
    return call.name == "tool_search"
  }
  try await agent.perform(search, assistant: ["role": "assistant", "tool_calls": [search, save]])
  #expect(names == ["tool_search"])
  #expect(toolkit.definitions.map(\.0).contains("write_file"))
  try await agent.perform(save, assistant: ["role": "assistant", "tool_calls": [save]])
  #expect(names == ["tool_search", "write_file"])
  #expect(try ProjectFiles(root).list(".").isEmpty)
}

@Test func stableRowsAndChainedOutputAreIndependent() {
  for policy in [CalculationInput.Policy.previous, .explain, .stable] {
    var calculation = CalculationInput(policy)
    calculation.record(tool: "read_file", result: "4\n7")
    calculation.record(tool: "repl", result: "11")
    #expect(calculation.value == (policy == .stable ? "4\n7" : "11"))
    calculation.record(tool: "read_file", result: "new")
    #expect(calculation.value == "new")
    calculation.record(tool: "fetch", result: nil)
    #expect(calculation.value == nil)
    calculation.record(tool: "read_file", result: "other")
    calculation.clear()
    #expect(calculation.value == nil)
  }
}

@MainActor @Test func historicalInputIsExplicitAndRediscoveryIsFresh() async throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let parent = try Toolkit(
    root, discovery: ToolDiscovery(policy: .calculator),
    calculationPolicy: .stable, storage: root.appendingPathComponent("state"))
  let help = try #require(parent.definitions.first { $0.0 == "repl" }?.1)
  #expect(help.contains("last non-REPL"))
  #expect(!help.contains("previous result as text"))
  let session = Agent(toolkit: parent)
  session.approve = { _ in true }
  let search: Object = [
    "id": "lookup", "function": ["name": "tool_search", "arguments": #"{"query":"read_file"}"#],
  ]
  try await session.perform(search, assistant: ["role": "assistant", "tool_calls": [search]])
  #expect(parent.definitions.map(\.0).contains("read_file"))
  try Data("receipt359".utf8).write(to: root.appendingPathComponent("note.txt"))
  let read: Object = [
    "id": "read", "function": ["name": "read_file", "arguments": #"{"path":"note.txt"}"#],
  ]
  try await session.perform(read, assistant: ["role": "assistant", "tool_calls": [read]])
  _ = try await session.turn("/juni save experiment")
  let fresh = try Toolkit(
    root, discovery: ToolDiscovery(policy: .calculator),
    calculationPolicy: .stable, storage: root.appendingPathComponent("state"))
  _ = try await Agent(toolkit: fresh).turn("/juni resume experiment")
  #expect(fresh.memory.entries.contains { $0.excerpt.contains("receipt359") })
  #expect(fresh.definitions.map(\.0) == ["repl", "tool_search"])
}
