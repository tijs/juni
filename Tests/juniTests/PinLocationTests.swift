import Foundation
import Testing

@testable import juni

@MainActor @Test func pinnedPrefixRemainsStableWhileLaterTasksChange() throws {
  let records: [Object] = [
    ["role": "system", "content": "rules"],
    ["role": "user", "content": "original question"],
    ["role": "assistant", "content": "reported decision"],
    ["role": "user", "content": "next task"],
  ]
  var first = Array(records.prefix(3))
  var second = records
  Agent.attachNotes("hold = 872", to: &first)
  Agent.attachNotes("hold = 872", to: &second)
  #expect(NSArray(array: first).isEqual(to: Array(second.prefix(3))))
  #expect(second[0]["content"] as? String == "rules")
  #expect(second[3]["content"] as? String == "next task")
  #expect(records[1]["content"] as? String == "original question")
  var changed = records
  Agent.attachNotes("hold = 943", to: &changed)
  let adjusted = try #require(changed[1]["content"] as? String)
  #expect(!adjusted.contains("872") && adjusted.contains("943"))
  var cleared = records
  Agent.attachNotes("", to: &cleared)
  #expect(NSArray(array: cleared).isEqual(to: records))
  var shorter = try #require(Agent.shorterHistory(records))
  Agent.attachNotes("hold = 943", to: &shorter)
  #expect((shorter[1]["content"] as? String)?.contains("943") == true)
}
