import Foundation
import Testing

@testable import juni

@MainActor @Test func emptyCompletionRetriesOnceWithoutReplayingActions() async throws {
  var empty = Reply()
  empty.finish = "stop"
  empty.content = "  \n"
  empty.usage = ["completion_tokens": 15]
  var attempts = [Bool]()
  let final = try await Agent.respond(allowRetry: true) { retry in
    attempts.append(retry)
    return empty
  }
  #expect(attempts == [false, true])
  #expect(throws: Failure.self) { try final.validateAnswer() }
  var ok = empty
  ok.content = "ready"
  let recovered = try await Agent.respond(allowRetry: true) { $0 ? ok : empty }
  try recovered.validateAnswer()
  var action = empty
  action.calls[0] = ["id": "abc"]
  for reply in [action, ok, Reply(finish: "length"), Reply(finish: "tool_calls")] {
    _ = try await Agent.respond(allowRetry: true) { retry in
      #expect(!retry)
      return reply
    }
  }
  #expect(throws: Failure.self) { try action.validateAnswer() }
}

@Test func selectedStreamIdentityIsChecked() throws {
  var reply = Reply(expectedModel: "glimmer-1.5-iq3")
  _ = try reply.consume(["model": "glimmer-1.5-iq3", "choices": []])
  #expect(throws: Failure.self) { try reply.consume(["model": "majorana-1", "choices": []]) }
}
