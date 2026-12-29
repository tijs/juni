import Foundation
import Testing

@testable import juni

@Test func commandFilterRunsWithoutShell() async throws {
  #expect(try await LocalCompute.execute("sort", input: "z\na\n") == "a\nz\n")
  await #expect(throws: Failure.self) { try await LocalCompute.execute("ls /", input: "") }
  await #expect(throws: Failure.self) { try await LocalCompute.execute("sort ; date", input: "") }
}

@MainActor @Test func sessionIsolationAndTimeout() async throws {
  let binary =
    ProcessInfo.processInfo.environment["JUNI_TEST_BINARY"]
    ?? Bundle(for: ComputeTestBundle.self).bundleURL.deletingLastPathComponent()
    .appendingPathComponent("juni").path
  let a = Calculator(binary: binary)
  let b = Calculator(binary: binary)
  defer {
    a.stop()
    b.stop()
  }
  #expect(try await a.evaluate("var n = Number(input); n + 4", input: "5") == "9")
  await #expect(throws: ScriptError.self) { try await a.evaluate("input.split('\n')", input: "x") }
  #expect(
    try await a.evaluate(
      "lines.slice(1).map(Number).reduce((a,b)=>a+b,0)", input: "quantity\r\n3\r\n8\r\n") == "11")
  await #expect(throws: ScriptError.self) { try await a.evaluate("'x'.repeat(262145)", input: "") }
  #expect(try await a.evaluate("n * 7", input: "") == "35")
  #expect(try await b.evaluate("typeof n", input: "") == "undefined")
  #expect(
    try await b.evaluate(
      "[typeof fetch, typeof require, typeof process, typeof ObjC].join(',')", input: "")
      == "undefined,undefined,undefined,undefined")
  await #expect(throws: Failure.self) { try await b.evaluate("while (true) {}", input: "") }
}
private final class ComputeTestBundle {}

@Test func allAdvertisedCommandsRun() async throws {
  for command in LocalCompute.programs.keys.sorted() {
    do {
      let result = try await LocalCompute.execute(command, input: "3\n2\n2\n")
      #expect(!result.isEmpty)
    } catch { Issue.record("Command \(command) failed: \(error)") }
  }
}

@Test func processOutputCapAndCancellation() async throws {
  await #expect(throws: Failure.self) {
    try await ToolProcess.run("/bin/echo", ["hello"], limit: 2, seconds: 2)
  }
  let child = Task { try await ToolProcess.run("/bin/sleep", ["12"], limit: 4096, seconds: 20) }
  try await Task.sleep(for: .milliseconds(120))
  child.cancel()
  await #expect(throws: CancellationError.self) { try await child.value }
}

@Test func commandsCanFinishBeforeConsumingAllInput() async throws {
  let text = String(repeating: "line\n", count: 50000)
  #expect(
    try await LocalCompute.execute("head", input: text) == String(repeating: "line\n", count: 10))
  #expect(try await !LocalCompute.execute("date", input: text).isEmpty)
}

@MainActor @Test func freshJavaScriptChecksAreStrict() async throws {
  let binary = Bundle(for: ComputeTestBundle.self).bundleURL.deletingLastPathComponent()
    .appendingPathComponent("juni").path
  let source = "function square(n) { return n*n } // input"
  try await LocalCompute.check(source, expression: "square(8) === 64", binary: binary)
  await #expect(throws: Failure.self) {
    try await LocalCompute.check(source, expression: "square(8) === 1", binary: binary)
  }
  await #expect(throws: Failure.self) {
    try await LocalCompute.check(source, expression: "'true'", binary: binary)
  }
  await #expect(throws: ScriptError.self) {
    try await LocalCompute.check("let x=2", expression: "square(x) === 4", binary: binary)
  }
  await #expect(throws: ScriptError.self) {
    try await LocalCompute.check("throw Error('broken')", expression: "true", binary: binary)
  }
}

@MainActor @Test func combinedCalculationRetainsSourceAndChainsResults() async throws {
  let binary =
    ProcessInfo.processInfo.environment["JUNI_TEST_BINARY"]
    ?? Bundle(for: ComputeTestBundle.self).bundleURL.deletingLastPathComponent()
    .appendingPathComponent("juni").path
  let worker = Calculator(binary: binary)
  defer { worker.stop() }
  var state = CalculationInput(.combined)
  state.record(tool: "read_file", result: "4\n7\n")
  func run(_ code: String) async throws -> String {
    let output = try await worker.evaluate(code, input: state.value ?? "", last: state.lastBinding)
    state.record(tool: "repl", result: output)
    return output
  }
  #expect(try await run("last === '' && lines.map(Number).reduce((a,b)=>a+b)") == "11")
  #expect(try await run("Number(last) / lines.length") == "5.5")
  await #expect(throws: ScriptError.self) { try await run("throw Error('test')") }
  #expect(try await run("Number(last) + Number(input[0])") == "9.5")
  state.record(tool: "read_file", result: "new")
  #expect(try await run("JSON.stringify([input,lines,last])") == #"["new",["new"],""]"#)
  state.clear()
  #expect(try await run("input.length + lines.length + last.length") == "0")
  #expect(CalculationInput().lastBinding == nil)
  #expect(CalculationInput(.combined).lastBinding == "")
}

@MainActor @Test func sandboxWorkerResolvesTemporaryPathAliases() async throws {
  let directory = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: directory) }
  let source = ProcessInfo.processInfo.environment["JUNI_TEST_BINARY"]
    ?? Bundle(for: ComputeTestBundle.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("juni").path
  let path = directory.appendingPathComponent("worker").path
  try FileManager.default.copyItem(atPath: source, toPath: path)
  let alias = directory.appendingPathComponent("link").path
  try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: path)
  let args = try LocalCompute.sandbox(alias)
  let target = try #require(args.last)
  #expect(target != alias)
  #expect(args[1] == "EXE=" + target)
  #expect(throws: Failure.self) { try LocalCompute.sandbox(path + ".missing") }
  #expect(throws: Failure.self) { try LocalCompute.sandbox(path + "\0ignored") }
  let worker = Calculator(binary: alias)
  defer { worker.stop() }
  let answer = try await worker.evaluate("Number(input) + 1", input: "41")
  #expect(answer == "42")
}
