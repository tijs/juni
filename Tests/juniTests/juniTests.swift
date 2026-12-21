import Testing

@testable import juni

@Test func helpIdentifiesTheExecutable() {
  #expect(Juni.help.contains("juni --help"))
}

@Test func streamAssemblesToolArguments() throws {
  var reply = Reply()
  for part in ["{\"path\":", "\"flag.txt\"}"] {
    let fragment: Object = ["index": 0, "function": ["arguments": part]]
    let delta: Object = ["tool_calls": [fragment]]
    let frame: Object = ["model": "majorana-1", "choices": [["delta": delta]]]
    let output = try reply.consume(frame)
    #expect(output.isEmpty)
  }
  let fn = try #require(reply.calls[0]?["function"] as? Object)
  #expect(fn["arguments"] as? String == "{\"path\":\"flag.txt\"}")
}

@Test func rejectsWrongModelAndMalformedCalls() {
  var reply = Reply()
  #expect(throws: Failure.self) {
    try reply.consume(["model": "unknown", "choices": []])
  }
  #expect(throws: Failure.self) {
    try reply.consume(["model": "majorana-1", "choices": [["delta": ["tool_calls": [Object()]]]]])
  }
}

@MainActor @Test func benchmarkRefusesExternalDestinations() throws {
  let env = [
    "CODING_TOKEN": "local-test", "CODING_RESERVE": "2048",
    "CODING_BRIDGE": "http://127.0.0.1:18241",
  ]
  let bridge = try Benchmark(environment: env)
  #expect(bridge.reserve == 2048)
  for endpoint in [
    "https://example.org:8080", "http://127.0.0.1:8888@localhost:4321",
    "http://127.0.0.1:1234/path",
  ] {
    var invalid = env
    invalid["CODING_BRIDGE"] = endpoint
    #expect(throws: Failure.self) { try Benchmark(environment: invalid) }
  }
}

@Test func reviewOnlyAfterFirstPassingCheck() throws {
  var review = FirstPassReview()
  #expect(review.reminder(tool: "write_file", result: ["passed": true]) == nil)
  #expect(review.reminder(tool: "run_tests", result: ["passed": false]) == nil)
  #expect(review.reminder(tool: "run_tests", result: ["error": "oops"]) == nil)
  let first = review.reminder(tool: "run_tests", result: ["passed": true])
  let message = try #require(first)
  #expect(message.contains("original task"))
  #expect(review.reminder(tool: "run_tests", result: ["passed": false]) == nil)
  #expect(review.reminder(tool: "run_tests", result: ["passed": true]) == nil)
}

@MainActor @Test func benchmarkReviewRequiresOptIn() throws {
  var env = [
    "CODING_TOKEN": "local-test", "CODING_RESERVE": "2048",
    "CODING_BRIDGE": "http://127.0.0.1:18241",
  ]
  #expect(try !Benchmark(environment: env).reviewAfterPass)
  env["CODING_REVIEW"] = "first-pass"
  #expect(try Benchmark(environment: env).reviewAfterPass)
  env["CODING_REVIEW"] = "unknown"
  #expect(throws: Failure.self) { try Benchmark(environment: env) }
}
