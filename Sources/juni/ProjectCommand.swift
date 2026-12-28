import Foundation

struct ProjectOptions {
  var auto = false
  private var policy: ToolDiscovery.Policy = .directory

  init() {}

  init?(_ flags: [String]) {
    var modeSelected = false
    for flag in flags {
      switch flag {
      case "--start-mei" where !auto: auto = true
      case "--lightweight", "--full-tools":
        guard !modeSelected else { return nil }
        modeSelected = true
        policy = flag == "--full-tools" ? .feedback : .directory
      default: return nil
      }
    }
  }

  @MainActor func toolkit(_ directory: URL) throws -> Toolkit {
    try Toolkit(directory, startMei: auto,
      discovery: ToolDiscovery(policy: policy))
  }
}

/// A one-shot client for the same project agent used by ACP. stdout is a
/// sequence of JSON records. Approval replies on stdin must match a fresh ID.
@MainActor
enum ProjectCommand {
  static func run(_ arguments: [String]) async throws {
    let args = Array(arguments.suffix(2))
    guard let options = ProjectOptions(Array(arguments.dropLast(2))),
      args.count == 2, !args[0].isEmpty, !args[1].isEmpty,
      !["--start-mei", "--lightweight", "--full-tools"].contains(args[0]) else {
      throw Failure("Expected juni work [--start-mei] [--lightweight | --full-tools] PROJECT PROMPT")
    }
    let directory = URL(fileURLWithPath: args[0], isDirectory: true)
    let toolkit = try options.toolkit(directory)
    let agent = Agent(toolkit: toolkit)
    func emit(_ record: Object) {
      guard var bytes = try? JSONSerialization.data(withJSONObject: record, options: .sortedKeys)
      else { return }
      bytes.append(10)
      FileHandle.standardOutput.write(bytes)
    }
    agent.update = emit
    agent.approve = { call in
      let action = toolkit.permission(call)
      let token = UUID().uuidString
      emit(["permission": token, "title": action.title, "arguments": action.input])
      guard let response = readLine(),
        let answer = try? JSONDecoder().decode([String: String].self, from: Data(response.utf8))
      else { return false }
      return answer == ["allow": token]
    }
    let result = try await agent.turn(args[1])
    var summary = toolkit.usage
    summary["stopReason"] = result
    emit(summary)
  }
}
