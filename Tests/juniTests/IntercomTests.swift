import Foundation
import Testing

@testable import juni

@Test func privateInboxesAndCorrelatedReplies() throws {
  var team = Intercom()
  try team.add("venue", path: "venue.txt", task: "count seats")
  try team.add("tickets", path: "tickets.txt", task: "count visitors")
  #expect(throws: Failure.self) { try team.add("other", path: "../notes", task: "count") }
  #expect(throws: Failure.self) { try team.add("venue", path: "x", task: "different") }
  #expect(throws: Failure.self) { try team.send("news", from: "venue", to: "other") }
  let id = try team.send("check", from: "parent", to: "venue")
  #expect(try team.send("check", from: "parent", to: "venue") == id)
  #expect(throws: Failure.self) {
    try team.send("before delivery", from: "venue", to: "parent", replyTo: id)
  }
  let peer = try team.send("seat revision", from: "tickets", to: "venue")
  let restored = try JSONDecoder().decode(Intercom.self, from: JSONEncoder().encode(team))
  team = restored
  #expect(try team.start("venue").1.map(\.id) == [id, peer])
  #expect(team.receive("venue").isEmpty)
  #expect(throws: Failure.self) { try team.start("venue") }
  #expect(throws: Failure.self) {
    try team.send("wrong recipient", from: "tickets", to: "parent", replyTo: id)
  }
  try team.finish("venue", answer: "86", request: id)
  #expect(team.receive("parent").map(\.replyTo) == [id])
  #expect(throws: Failure.self) {
    try team.send("second", from: "venue", to: "parent", replyTo: id)
  }
  #expect(Intercom().log.isEmpty)
  let followup = try team.send("confirm", from: "parent", to: "venue")
  _ = try team.start("venue")
  try team.finish("venue", answer: nil, request: followup)
  #expect(team.members.first?.state == "interrupted")
  #expect(throws: Failure.self) { try team.finish("venue", answer: "late", request: followup) }
}

@MainActor @Test func teamHasOneAllowance() throws {
  let shared = TurnAllowance()
  for _ in 0..<36 { try shared.action() }
  #expect(throws: Failure.self) { try shared.action() }
  for _ in 0..<12 {
    try shared.request()
    shared.charge(Reply())
  }
  #expect(throws: Failure.self) { try shared.request() }
}
