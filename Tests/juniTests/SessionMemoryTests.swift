import Foundation
import Testing

@testable import juni

private func memoryCall(_ name: String, _ args: [String: String]) throws -> Call {
  let payload = String(decoding: try JSONEncoder().encode(args), as: UTF8.self)
  return try Call(
    ["id": "call", "function": ["name": name, "arguments": payload]],
    definitions: Toolkit.definitions)
}

@MainActor @Test func resumeRestoresEvidenceWithoutGrantingEdits() async throws {
  let project = try scratchFolder()
  let storage = try scratchFolder()
  let other = try scratchFolder()
  defer { for url in [project, storage, other] { try? FileManager.default.removeItem(at: url) } }
  let source = project.appendingPathComponent("oak.txt")
  try Data("EUR 920 including floors".utf8).write(to: source)
  let first = try Toolkit(project, storage: storage)
  let original = Agent(toolkit: first)
  let read = try memoryCall("read_file", ["path": "oak.txt"])
  _ = try await first.perform(read) { _ in true }
  #expect(try await original.turn("/juni save house") == "end_turn")
  await #expect(throws: Failure.self) { try await original.turn("/juni save house") }
  let second = try Toolkit(project, storage: storage)
  let next = Agent(toolkit: second)
  #expect(try await next.turn("/juni resume house") == "end_turn")
  let write = try memoryCall("write_file", ["path": "oak.txt", "content": "new"])
  #expect(second.permission(write).title.contains("create only"))
  await #expect(throws: Failure.self) { try await second.perform(write) { _ in true } }
  #expect(try String(contentsOf: source, encoding: .utf8) == "EUR 920 including floors")
  try Data("EUR 800 excluding floors".utf8).write(to: source)
  let documents = try memoryCall("documents", ["path": ".", "query": "floors"])
  let current = try await second.perform(documents) { _ in true }
  #expect(current.contains("Changed since previous check: oak.txt"))
  #expect(current.contains("800"))
  let recall = try memoryCall("recall", ["query": "920"])
  let list = try await second.perform(recall) { _ in true }
  #expect(list.contains("#1 read_file"))
  let open = try memoryCall("reopen", ["number": "1"])
  let prior = try await second.perform(open) { _ in true }
  #expect(prior.contains("Known changes: oak.txt"))
  #expect(prior.contains("920"))
  #expect(throws: Failure.self) { try Toolkit(other, storage: storage).restore("house") }
  #expect(throws: Failure.self) { try second.restore("house") }
  #expect(throws: Failure.self) { try first.store.save(first.memory, name: "../escape") }
  let record = first.store.directory.appendingPathComponent("house.json")
  try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: record.path)
  #expect(throws: Failure.self) { try first.store.load("house") }
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: record.path)
  try Data("invalid".utf8).write(to: record)
  #expect(throws: Failure.self) { try first.store.load("house") }
}

@Test func historyStaysBoundedAndNeverAliasesOldNumbers() throws {
  var memory = SessionMemory()
  for i in 1...71 { memory.record("note", text: "\(i) " + String(repeating: "界", count: 2000)) }
  #expect(memory.valid)
  #expect(memory.entries.count == 64)
  #expect(memory.entries.first?.number == 8)
  #expect(throws: Failure.self) { try memory.reopen("1", known: [:]) }
  #expect(try memory.reopen("#71", known: [:]).contains("[excerpt]"))
  #expect(try memory.recall("71").contains("#71"))
}

@MainActor @Test func explicitMemoryLifecycleAndProjectBoundaries() async throws {
  let project = try scratchFolder()
  let storage = try scratchFolder()
  defer { for url in [project, storage] { try? FileManager.default.removeItem(at: url) } }
  let local = try Toolkit(project, storage: storage)
  let agent = Agent(toolkit: local)
  let decision = try memoryCall("remember", ["key": "room", "text": "Oak"])
  await #expect(throws: Failure.self) { try await local.perform(decision) { _ in false } }
  #expect(local.memory.notes.isEmpty)
  local.startTurn()
  _ = try await local.perform(decision) { _ in true }
  for i in 0..<80 { local.memory.record("old", text: "\(i)") }
  #expect(local.budget.contains("room = Oak"))
  _ = try await agent.turn("/juni save rooms")
  #expect(try local.store.names() == ["rooms"])
  let restored = try Toolkit(project, storage: storage)
  try restored.restore("rooms")
  #expect(restored.budget.contains("room = Oak"))
  _ = try await restored.perform(memoryCall("forget", ["key": "room"])) { _ in true }
  #expect(!restored.budget.contains("Oak"))
  #expect(local.budget.contains("Oak"))
  _ = try await agent.turn("/juni remove rooms")
  #expect(try local.store.names().isEmpty)
  #expect(throws: Failure.self) { try local.store.load("rooms") }
}

@MainActor @Test func aPlanCannotReuseAnObservationOrCompletePastAFailedCheck() async throws {
  let project = try scratchFolder()
  let storage = try scratchFolder()
  defer { for url in [project, storage] { try? FileManager.default.removeItem(at: url) } }
  let local = try Toolkit(project, storage: storage)
  try Data("oak".utf8).write(to: project.appendingPathComponent("note"))
  let plan = try memoryCall(
    "plan", ["objective": "Check the room", "steps": "Read the note\nConfirm the room"])
  let read = try memoryCall("read_file", ["path": "note"])
  let done = try memoryCall("progress", ["action": "finish", "note": "verified"])
  let resume = try memoryCall("progress", ["action": "resume", "note": "check again"])
  let check = try memoryCall("check_js", ["path": "not-read.js", "check": "true"])
  func run(_ call: Call) async throws { _ = try await local.perform(call) { _ in true } }
  try await run(plan)
  await #expect(throws: Failure.self) { try await run(done) }
  try await run(read)
  try await run(done)
  #expect(local.memory.plan?.current == 1)
  await #expect(throws: Failure.self) { try await run(done) }
  try await run(read)
  await #expect(throws: Failure.self) { try await run(check) }
  await #expect(throws: Failure.self) { try await run(done) }
  #expect(local.memory.plan?.blocker != nil)
  try local.store.save(local.memory, name: "incomplete")
  let restored = try Toolkit(project, storage: storage)
  try restored.restore("incomplete")
  #expect(restored.memory.plan?.current == 1)
  #expect(restored.memory.plan?.blocker != nil)
  try await run(resume)
  try await run(read)
  try await run(done)
  #expect(local.memory.plan?.current == nil)
}

@Test func earlierCheckpointsAcquireEmptyOptionalState() throws {
  let data = Data(
    #"{"entries":[{"number":1,"label":"Question","excerpt":"Price?","versions":{}}],"next":2}"#.utf8
  )
  let memory = try JSONDecoder().decode(SessionMemory.self, from: data)
  #expect(memory.valid)
  #expect(memory.team.members.isEmpty)
  #expect(memory.notes.isEmpty)
  #expect(memory.overview.contains("Price?"))
}

@MainActor @Test func decliningWritesAlsoBlocksAnAlternateEditInTheSameTurn() async throws {
  let project = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: project) }
  let local = try Toolkit(project)
  let source = project.appendingPathComponent("paper")
  try Data("original".utf8).write(to: source)
  let read = try memoryCall("read_file", ["path": "paper"])
  let write = try memoryCall("write_file", ["path": "paper", "content": "new"])
  let edit = try memoryCall(
    "edit_file", ["path": "paper", "old": "original", "replacement": "new"])
  _ = try await local.perform(read) { _ in true }
  await #expect(throws: Failure.self) { try await local.perform(write) { _ in false } }
  await #expect(throws: Failure.self) {
    try await local.perform(edit) { _ in
      Issue.record("Asked twice")
      return true
    }
  }
  #expect(try String(contentsOf: source, encoding: .utf8) == "original")
  local.startTurn()
  _ = try await local.perform(edit) { _ in true }
  #expect(try String(contentsOf: source, encoding: .utf8) == "new")
}

@Test func validJSONWithDamagedCheckpointPayloadFailsClosed() throws {
  let storage = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: storage) }
  let store = SessionStore(directory: storage, projectID: "sample")
  var memory = SessionMemory()
  memory.record("Answer", text: "Oak")
  try memory.team.add("reader", path: "oak.txt", task: "read")
  try memory.team.send("Check", from: "parent", to: "reader")
  try store.save(memory, name: "one")
  #expect(try store.load("one").team.log.count == 1)
  let target = store.directory.appendingPathComponent("one.json")
  var wrapper = try #require(
    try JSONSerialization.jsonObject(with: Data(contentsOf: target)) as? Object)
  let field = try #require(wrapper["payload"] as? String)
  let body = try #require(Data(base64Encoded: field))
  let damaged = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "Oak", with: "Elm")
  wrapper["payload"] = Data(damaged.utf8).base64EncodedString()
  try JSONSerialization.data(withJSONObject: wrapper).write(to: target)
  #expect(throws: Failure.self) { try store.load("one") }
}

@MainActor @Test func missingLinkedSourceCannotBeReusedFromHistory() async throws {
  let project = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: project) }
  try Data("See supplement.txt for the rate.".utf8).write(
    to: project.appendingPathComponent("index.txt"))
  try Data("Rate 807".utf8).write(to: project.appendingPathComponent("supplement.txt"))
  let local = try Toolkit(project)
  let lookup = try memoryCall("documents", ["path": ".", "query": "Find rate in index.txt"])
  let initial = try await local.perform(lookup) { _ in true }
  #expect(initial.contains("supplement.txt:1"))
  try FileManager.default.removeItem(at: project.appendingPathComponent("supplement.txt"))
  let updated = try await local.perform(lookup) { _ in true }
  #expect(!updated.contains("807"))
  #expect(updated.contains("Unavailable since the last read: supplement.txt"))
  #expect(
    try local.memory.reopen("1", known: local.evidence).contains("Known changes: supplement.txt"))
  let named = try memoryCall("documents", ["path": ".", "query": "Rate in supplement.txt"])
  await #expect(throws: Failure.self) { try await local.perform(named) { _ in true } }
}

@MainActor @Test func documentWithdrawalSurvivesResumeUntilRechecked() async throws {
  let project = try scratchFolder()
  let storage = try scratchFolder()
  defer { for url in [project, storage] { try? FileManager.default.removeItem(at: url) } }
  let file = project.appendingPathComponent("rate.txt")
  try Data("Rate 807".utf8).write(to: file)
  try Data("Rate table".utf8).write(to: project.appendingPathComponent("index.txt"))
  let first = try Toolkit(project, storage: storage)
  func savedVersion(_ name: String) throws -> Int {
    let path = first.store.directory.appendingPathComponent(name + ".json")
    let bytes = try Data(contentsOf: path)
    let wrapper = try #require(JSONSerialization.jsonObject(with: bytes) as? Object)
    #expect(wrapper["schema"] as? Int == 2)
    let field = try #require(wrapper["payload"] as? String)
    let payload = try #require(Data(base64Encoded: field))
    let record = try #require(JSONSerialization.jsonObject(with: payload) as? Object)
    return try #require(record["schema"] as? Int)
  }
  let lookup = try memoryCall("documents", ["path": ".", "query": "rate"])
  _ = try await first.perform(lookup) { _ in true }
  try FileManager.default.removeItem(at: file)
  let after = try await first.perform(lookup) { _ in true }
  #expect(after.contains("Unavailable since the last read: rate.txt"))
  _ = try await Agent(toolkit: first).turn("/juni save withdrawn")
  #expect(try savedVersion("withdrawn") == 3)
  try Data("Rate 807".utf8).write(to: file)
  let second = try Toolkit(project, storage: storage)
  try second.restore("withdrawn")
  let open = try memoryCall("reopen", ["number": "1"])
  let recalled = try await second.perform(open) { _ in true }
  #expect(recalled.contains("Known changes: rate.txt"))
  let recall = try memoryCall("recall", ["query": "807"])
  let results = try await second.perform(recall) { _ in true }
  #expect(results.contains("Known changes: rate.txt"))
  let current = try await second.perform(lookup) { _ in true }
  #expect(current.contains("Changed since previous check: rate.txt"))
  let checked = try await second.perform(open) { _ in true }
  #expect(!checked.contains("Known changes:"))
  _ = try await Agent(toolkit: second).turn("/juni save returned")
  #expect(try savedVersion("returned") == 2)
  let third = try Toolkit(project, storage: storage)
  try third.restore("returned")
  #expect(third.evidence["rate.txt"] == digest(Data("Rate 807".utf8)))
}

@MainActor @Test func ownWritesInvalidatePriorEvidenceWithoutGrantingEdits() async throws {
  let project = try scratchFolder()
  let storage = try scratchFolder()
  defer { for url in [project, storage] { try? FileManager.default.removeItem(at: url) } }
  let file = project.appendingPathComponent("rate.txt")
  try Data("Rate 807".utf8).write(to: file)
  let local = try Toolkit(project, storage: storage)
  let read = try memoryCall("read_file", ["path": "rate.txt"])
  let edit = try memoryCall("edit_file", ["path": "rate.txt", "old": "807", "replacement": "808"])
  let write = try memoryCall("write_file", ["path": "rate.txt", "content": "Rate 809"])
  _ = try await local.perform(read) { _ in true }
  _ = try await local.perform(edit) { _ in true }
  #expect(local.evidence["rate.txt"] == digest(Data("Rate 808".utf8)))
  #expect(local.permission(write).title.contains("create only"))
  _ = try await local.perform(read) { _ in true }
  _ = try await local.perform(write) { _ in true }
  #expect(local.permission(write).title.contains("create only"))
  _ = try await Agent(toolkit: local).turn("/juni save changes")
  let resumed = try Toolkit(project, storage: storage)
  try resumed.restore("changes")
  #expect(resumed.evidence["rate.txt"] == digest(Data("Rate 809".utf8)))
  #expect(resumed.permission(write).title.contains("create only"))
  for number in ["1", "3"] {
    #expect(try resumed.memory.reopen(number, known: resumed.evidence).contains("Known changes: rate.txt"))
  }
}

@MainActor @Test func resumedPinsAreAttachedOnceAndCanBeReplaced() async throws {
  let project = try scratchFolder()
  let storage = try scratchFolder()
  defer { for url in [project, storage] { try? FileManager.default.removeItem(at: url) } }
  for completed in [false, true] {
    let name = completed ? "later" : "early"
    let source = try Toolkit(project, storage: storage)
    _ = try source.memory.remember("room", text: "Oak-8871")
    if completed {
      source.memory.record("Question", text: "When?")
      source.memory.record("Answer", text: "Monday")
    }
    try source.store.save(source.memory, name: name)
    let local = try Toolkit(project, storage: storage)
    let agent = Agent(toolkit: local)
    var visible = ""
    agent.update = { update in
      visible += (update["content"] as? Object)?["text"] as? String ?? ""
    }
    _ = try await agent.turn("/juni resume " + name)
    #expect(visible.contains("room = Oak-8871"))
    func payload() -> String {
      var messages = agent.history
      Agent.attachNotes(local.memory.activeNotes, to: &messages)
      return messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
    }
    #expect(payload().components(separatedBy: "Oak-8871").count == 2)
    _ = try local.memory.remember("room", text: "Elm-5541")
    #expect(!payload().contains("Oak-8871"))
    #expect(payload().contains("Elm-5541"))
    _ = try local.memory.forget("room")
    #expect(!payload().contains("Elm-5541"))
    #expect(!payload().contains("Oak-8871"))
    if completed { #expect(payload().contains("Monday")) }
    #expect(try local.store.load(name).notes["room"] == "Oak-8871")
  }
}

@MainActor @Test func approvedFailedRereadRetiresEvidenceAndReplacementRights() async throws {
  let project = try scratchFolder()
  let storage = try scratchFolder()
  defer { for url in [project, storage] { try? FileManager.default.removeItem(at: url) } }
  let source = project.appendingPathComponent("quote.txt")
  let original = Data("Rate 807".utf8)
  try original.write(to: source)
  let kit = try Toolkit(project, storage: storage)
  let read = try memoryCall("read_file", ["path": "quote.txt"])
  let write = try memoryCall("write_file", ["path": "quote.txt", "content": "new"])
  _ = try await kit.perform(read) { _ in true }
  try FileManager.default.removeItem(at: source)
  await #expect(throws: Failure.self) { try await kit.perform(read) { _ in false } }
  #expect(kit.evidence["quote.txt"] == digest(original))
  kit.startTurn()
  await #expect(throws: Failure.self) { try await kit.perform(read) { _ in true } }
  #expect(kit.permission(write).title.contains("create only"))
  #expect(try kit.memory.reopen("1", known: kit.evidence).contains("Known changes: quote.txt"))
  _ = try await Agent(toolkit: kit).turn("/juni save withdrawn")
  let restored = try Toolkit(project, storage: storage)
  try restored.restore("withdrawn")
  #expect(restored.evidence["quote.txt"] == "unavailable")
  try original.write(to: source)
  await #expect(throws: Failure.self) { try await kit.perform(write) { _ in true } }
  #expect(try Data(contentsOf: source) == original)
  _ = try await kit.perform(read) { _ in true }
  #expect(kit.permission(write).title.contains("replace if unchanged"))
}

@MainActor @Test func changedJavaScriptRequiresAReadBeforeReplacement() async throws {
  let project = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: project) }
  let source = project.appendingPathComponent("calc.js")
  try Data("const answer = 4".utf8).write(to: source)
  let kit = try Toolkit(project)
  let read = try memoryCall("read_file", ["path": "calc.js"])
  let check = try memoryCall("check_js", ["path": "calc.js", "check": "answer === 4"])
  let write = try memoryCall("write_file", ["path": "calc.js", "content": "other"])
  _ = try await kit.perform(read) { _ in true }
  await #expect(throws: Failure.self) {
    try await kit.perform(check) { _ in
      try Data("const answer = 5".utf8).write(to: source)
      return true
    }
  }
  #expect(kit.permission(write).title.contains("create only"))
  #expect(try kit.memory.reopen("1", known: kit.evidence).contains("Known changes: calc.js"))
}

@MainActor @Test func documentChangeRequiresFreshDirectRead() async throws {
  for query in ["rate", "missing.txt"] {
    let project = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: project) }
    let file = project.appendingPathComponent("rate.txt")
    let original = Data("Rate 807".utf8)
    try original.write(to: file)
    let kit = try Toolkit(project)
    let read = try memoryCall("read_file", ["path": "rate.txt"])
    let write = try memoryCall("write_file", ["path": "rate.txt", "content": "updated"])
    let scan = try memoryCall("documents", ["path": ".", "query": query])
    _ = try await kit.perform(read) { _ in true }
    let stable = try memoryCall("documents", ["path": ".", "query": "rate"])
    _ = try await kit.perform(stable) { _ in true }
    #expect(kit.permission(write).title.contains("replace if unchanged"))
    try Data("Rate 912".utf8).write(to: file)
    if query == "rate" {
      let result = try await kit.perform(scan) { _ in true }
      #expect(result.contains("Changed since previous check: rate.txt"))
    } else {
      await #expect(throws: Failure.self) { try await kit.perform(scan) { _ in true } }
    }
    #expect(kit.permission(write).title.contains("create only"))
    #expect(try kit.memory.reopen("1", known: kit.evidence).contains("Known changes: rate.txt"))
    try original.write(to: file)
    await #expect(throws: Failure.self) { try await kit.perform(write) { _ in true } }
    #expect(try Data(contentsOf: file) == original)
    _ = try await kit.perform(read) { _ in true }
    #expect(kit.permission(write).title.contains("replace if unchanged"))
  }
}

@MainActor @Test func staleReplacementRequiresFreshDirectRead() async throws {
  for action in ["edit_file", "write_file"] {
    for deleted in [false, true] {
      let root = try scratchFolder()
      defer { try? FileManager.default.removeItem(at: root) }
      let file = root.appendingPathComponent("rate.txt")
      let original = Data("Rate 807".utf8)
      try original.write(to: file)
      let kit = try Toolkit(root)
      let read = try memoryCall("read_file", ["path": "rate.txt"])
      let write = try memoryCall("write_file", ["path": "rate.txt", "content": "updated"])
      let edit = try memoryCall(
        "edit_file", ["path": "rate.txt", "old": "807", "replacement": "808"])
      let typo = try memoryCall(
        "edit_file", ["path": "rate.txt", "old": "809", "replacement": "808"])
      _ = try await kit.perform(read) { _ in true }
      await #expect(throws: Failure.self) { try await kit.perform(typo) { _ in true } }
      #expect(kit.permission(write).title.contains("replace if unchanged"))
      if deleted {
        try FileManager.default.removeItem(at: file)
      } else {
        try Data("Rate 912".utf8).write(to: file)
      }
      let attempt = action == "edit_file" ? edit : write
      await #expect(throws: Failure.self) { try await kit.perform(attempt) { _ in true } }
      #expect(kit.permission(write).title.contains("create only"))
      #expect(try kit.memory.reopen("1", known: kit.evidence).contains("Known changes: rate.txt"))
      try original.write(to: file)
      await #expect(throws: Failure.self) { try await kit.perform(edit) { _ in true } }
      #expect(try Data(contentsOf: file) == original)
      _ = try await kit.perform(read) { _ in true }
      _ = try await kit.perform(edit) { _ in true }
      #expect(try Data(contentsOf: file) == Data("Rate 808".utf8))
    }
  }
}
