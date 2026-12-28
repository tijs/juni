import Foundation

@main @MainActor
struct Juni {
  nonisolated static let version = "0.5.0"
  nonisolated static let help = """
    Juni — a local Swift agent harness for Mei
    Usage: juni --help
           juni --version
           juni acp [--fixtures PARENT [--approve-fixtures]]
           juni acp --glimmer-tools [--start-mei] [--lightweight | --full-tools]
           juni work [--start-mei] [--lightweight | --full-tools] PROJECT "prompt"
           juni run "prompt"
           juni documents [--project DIRECTORY [--save FILE] [--resume FILE] [--rank count|idf|diverse|coverage|fit|balanced] [--inspect]]
           juni benchmark (local-model-bench only)
           juni fixture DIRECTORY "prompt" [SESSION-UUID]
    Document searches use balanced by default, including on resume.
    Use acp --glimmer-tools for project files, web access and sandboxed calculations with ACP approvals.
    Project sessions start in lightweight mode. Add --full-tools to show all project tools up front.
    Fixture CLI runs authorize edits and visible tests in disposable Windows fixtures.
    """

  static func sessionFile(_ id: String) -> URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      ".local/share/juni/sessions/"
    ).appendingPathComponent(id + ".json")
  }

  static func main() async {
    umask(0o077)
    let args = Array(CommandLine.arguments.dropFirst())
    if args.count == 2, args[0] == "--pdf-worker", let page = Int(args[1]) {
      do { print(try PDFText.worker(page)) } catch { print(error.localizedDescription) }
      return
    }
    if args == ["--serve-glimmer"] {
      do { try await MeiHost.serve() } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
      }
      return
    }
    if args == ["--js-worker"] {
      LocalCompute.worker()
      return
    }
    if args == ["--version"] {
      print("juni " + version)
      return
    }
    if args.isEmpty || args == ["--help"] || args == ["-h"] {
      print(help)
      return
    }
    let options = ProjectOptions(Array(args.dropFirst(2)))
    let glimmerTools = args.prefix(2) == ["acp", "--glimmer-tools"] && options != nil
    if glimmerTools || args == ["acp"]
      || (args.prefix(2) == ["acp", "--fixtures"]
        && (args.count == 3 || (args.count == 4 && args.last == "--approve-fixtures")))
    {
      let parent =
        !glimmerTools && args.count > 2
        ? URL(fileURLWithPath: args[2]).resolvingSymlinksInPath() : nil
      let server = ACP(
        parent: parent, preapproved: parent != nil && args.count == 4,
        glimmerTools: glimmerTools, options: options ?? ProjectOptions()
      )
      let reader = Task.detached {
        while let line = readLine() { await server.receive(line) }
      }
      await reader.value
      await server.shutdown()
      return
    }
    do {
      if args.first == "work" {
        try await ProjectCommand.run(Array(args.dropFirst()))
        return
      }
      if args.first == "documents" {
        try await DocumentCommand.run(args)
        return
      }
      if args == ["benchmark"] {
        let bridge = try Benchmark(environment: ProcessInfo.processInfo.environment)
        guard let line = readLine(),
          let input = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object,
          let system = input["system"] as? String, let task = input["prompt"] as? String
        else { throw Failure("Expected a benchmark prompt") }
        let loop = Agent(benchmark: bridge, system: system)
        let reason = try await loop.turn(task)
        try bridge.emit(["event": "stop", "reason": reason])
        return
      }
      let agent: Agent
      let prompt: String
      if args.count == 2 && args.first == "run" {
        agent = try Agent()
        prompt = args[1]
      } else if (3...4).contains(args.count), args.first == "fixture" {
        let directory = URL(fileURLWithPath: args[1]).resolvingSymlinksInPath()
        let workspace = try Workspace(
          directory: directory, parent: directory.deletingLastPathComponent())
        let key = args.count == 4 ? args[3] : UUID().uuidString
        guard UUID(uuidString: key) != nil else { throw Failure("Invalid session identifier") }
        agent = try Agent(workspace: workspace, journal: sessionFile(key), resume: args.count == 4)
        FileHandle.standardError.write(Data("Session \(key)\n".utf8))
        agent.approve = { _ in true }
        prompt = args[2]
      } else {
        FileHandle.standardError.write(Data("Unknown command. Run juni --help.\n".utf8))
        exit(64)
      }
      agent.update = { change in
        if let content = change["content"] as? Object, let text = content["text"] as? String {
          FileHandle.standardOutput.write(Data(text.utf8))
        } else if let title = change["title"] as? String {
          FileHandle.standardError.write(Data((title + "\n").utf8))
        }
      }
      guard try await agent.turn(prompt) == "end_turn" else { throw Failure("Incomplete response") }
      print()
    } catch {
      FileHandle.standardError.write(Data("Juni: \(error.localizedDescription)\n".utf8))
      exit(1)
    }
  }
}
