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
  for policy in [CalculationInput.Policy.previous, .explain, .stable, .example] {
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

@MainActor @Test func linkedVerificationNeedsSuccessfulReadAndSeparateApproval() async throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let toolkit = try Toolkit(root, discovery: ToolDiscovery(policy: .linked, resetEachTurn: true))
  let agent = Agent(toolkit: toolkit)
  var approvals = [String]()
  agent.approve = { call in
    approvals.append(call.name)
    return call.name == "read_file"
  }
  let read: Object = [
    "id": "read", "function": ["name": "read_file", "arguments": #"{"path":"sample.js"}"#],
  ]
  let check: Object = [
    "id": "verify",
    "function": ["name": "check_js", "arguments": #"{"path":"sample.js","check":"x === 3"}"#],
  ]
  try await agent.perform(read, assistant: ["role": "assistant", "tool_calls": [read]])
  #expect(!toolkit.definitions.map(\.0).contains("check_js"))
  try Data("const x = 3".utf8).write(to: root.appendingPathComponent("sample.js"))
  try await agent.perform(read, assistant: ["role": "assistant", "tool_calls": [read, check]])
  #expect(approvals == ["read_file", "read_file"])
  #expect(toolkit.definitions.map(\.0).contains("check_js"))
  try await agent.perform(check, assistant: ["role": "assistant", "tool_calls": [check]])
  #expect(approvals.last == "check_js")
  toolkit.startTurn()
  #expect(!toolkit.definitions.map(\.0).contains("check_js"))
}

@MainActor @Test func briefPreservesFieldsAndConstraints() throws {
  let all = Toolkit.definitions
  let brief = ToolDiscovery(policy: .brief)
  let visible = brief.visible(all)
  #expect(visible.map(\.0) == all.map(\.0))
  #expect(visible.map(\.2) == all.map(\.2))
  #expect(!brief.canSearch)
  #expect(visible.first { $0.0 == "execute" }?.1 == all.first { $0.0 == "execute" }?.1)
  #expect(visible.first { $0.0 == "repl" }?.1.contains("lines") == true)
  var linked = ToolDiscovery(policy: .linked)
  linked.didRead("example.js.txt")
  #expect(linked.disclosed.isEmpty)
  linked.didRead("example.js")
  #expect(!linked.visible(all.filter { $0.0 == "read_file" }).map(\.0).contains("check_js"))
}

@MainActor @Test func correctionOnlyNamesAnOfferedToolAndNeverExecutesIt() async throws {
  let policy = ToolDiscovery(policy: .feedback)
  let all = Toolkit.definitions
  let raw: Object = [
    "id": "p", "function": ["name": "plan.plan", "arguments": #"{"objective":"x","steps":"y"}"#],
  ]
  #expect(policy.correction(raw, offered: all)?.contains("name plan ") == true)
  #expect(policy.correction(raw, offered: []) == nil)
  #expect(ToolDiscovery().correction(raw, offered: all) == nil)
  #expect(policy.visible(all).map(\.0) == all.map(\.0))
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let toolkit = try Toolkit(root, discovery: policy)
  let agent = Agent(toolkit: toolkit)
  var approvals = 0
  agent.approve = { _ in
    approvals += 1
    return true
  }
  try await agent.perform(raw, assistant: ["role": "assistant", "tool_calls": [raw]])
  #expect(approvals == 0)
  #expect(toolkit.memory.plan == nil)
}

@MainActor @Test func systemHintsAreScopedAndDoNotUnlockTools() throws {
  let all = Toolkit.definitions
  let core = ToolDiscovery(policy: .core)
  #expect(core.systemGuide(allowed: all).isEmpty)
  for policy in [ToolDiscovery.Policy.guide, .directory] {
    let study = ToolDiscovery(policy: policy)
    #expect(study.visible(all).map(\.0) == core.visible(all).map(\.0))
    let hint = study.systemGuide(allowed: all)
    #expect(hint.contains(policy == .guide ? "JavaScript calculations" : "repl"))
    #expect(!hint.contains("read_file"))
    #expect(!hint.contains("input is"))
    #expect(study.systemGuide(allowed: all.filter { $0.0 == "read_file" }).isEmpty)
    let subset = study.systemGuide(allowed: all.filter { $0.0 == "read_pdf" })
    #expect(!subset.contains("JavaScript") && !subset.contains("repl"))
    #expect(!study.visible(all).map(\.0).contains("repl"))
  }
}

@MainActor @Test func calculationExampleOnlyAffectsOfferedREPLHelp() throws {
  let policy = CalculationInput(.example)
  let original = Toolkit.definitions
  let described = policy.describe(original)
  #expect(original.map(\.0) == described.map(\.0))
  #expect(original.map(\.2) == described.map(\.2))
  for (before, after) in zip(original, described) {
    if before.0 == "repl" {
      #expect(after.1.hasPrefix(before.1))
      #expect(after.1.contains("var rows"))
    } else {
      #expect(after.1 == before.1)
    }
  }
}

@MainActor @Test func projectModesAreExplicitAndSessionScoped() throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  #expect(ProjectOptions(["--lightweight", "--lightweight"]) == nil)
  #expect(ProjectOptions(["--unknown"]) == nil)
  #expect(ProjectOptions(["--full-tools", "--full-tools"]) == nil)
  #expect(ProjectOptions(["--full-tools", "--lightweight"]) == nil)
  #expect(ProjectOptions(["--lightweight", "--start-mei", "--full-tools"]) == nil)
  let initial = try ProjectOptions().toolkit(root)
  #expect(initial.definitions.map(\.0) == ["list_files", "read_file", "write_file", "tool_search"])
  let full = try #require(ProjectOptions(["--full-tools"])).toolkit(root)
  for flags in [["--full-tools", "--start-mei"], ["--start-mei", "--full-tools"]] {
    let automatic = try #require(ProjectOptions(flags)).toolkit(root)
    #expect(automatic.startMei)
    #expect(automatic.definitions.map(\.0) == Toolkit.definitions.map(\.0))
  }
  #expect(full.definitions.map(\.0) == Toolkit.definitions.map(\.0))
  #expect(full.instructionsForSession == Toolkit.instructions)
  for flags in [["--start-mei", "--lightweight"], ["--lightweight", "--start-mei"]] {
    let opts = try #require(ProjectOptions(flags))
    let small = try opts.toolkit(root)
    #expect(small.startMei)
    #expect(small.definitions.map(\.0) == ["list_files", "read_file", "write_file", "tool_search"])
    #expect(small.instructionsForSession.contains("check_js"))
    let raw: Object = ["function": ["name": "check_js.check_js"]]
    #expect(small.correction(raw, offered: small.definitions) == nil)
    #expect(full.correction(raw, offered: full.definitions) != nil)
  }
}

@MainActor @Test func permanentToolsCannotCrowdOutCalculations() throws {
  var discovery = ToolDiscovery(policy: .directory)
  let query = "execute shell command calculate sum file"
  let result = try discovery.search(query, allowed: Toolkit.definitions)
  #expect(result.contains("repl"))
  #expect(!result.contains("read_file"))
  #expect(try discovery.search(query, allowed: Toolkit.definitions) == result)
  #expect(try discovery.search("read_file", allowed: Toolkit.definitions).contains("read_file"))
}
