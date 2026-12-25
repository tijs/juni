import CryptoKit
import Foundation

func digest(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

struct Call {
  var id: String
  var worker: String?
  let name: String
  let args: [String: String]

  static let definitions = [
    ("read_file", "Read a task file.", ["path"]),
    ("write_file", "Replace a task file with its complete new source.", ["path", "content"]),
    (
      "edit_file", "Replace one exact, unique substring in a task file.",
      ["path", "old", "replacement"]
    ),
    ("run_tests", "Run the visible tests against the current files.", []),
  ]
  static var schemas: [Object] {
    schemas(for: definitions)
  }

  static func schemas(for definitions: [(String, String, [String])]) -> [Object] {
    definitions.map { name, description, fields in
      let props = Dictionary(uniqueKeysWithValues: fields.map { ($0, ["type": "string"]) })
      let parameters: Object = [
        "type": "object", "properties": props, "required": fields, "additionalProperties": false,
      ]
      return [
        "type": "function",
        "function": ["name": name, "description": description, "parameters": parameters],
      ]
    }
  }

  init(_ raw: Object, definitions: [(String, String, [String])] = Call.definitions) throws {
    guard let id = raw["id"] as? String, !id.isEmpty,
      let function = raw["function"] as? Object,
      let name = function["name"] as? String,
      let fields = definitions.first(where: { $0.0 == name })?.2,
      let json = function["arguments"] as? String,
      let args = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)),
      Set(fields) == Set(args.keys)
    else { throw Failure("Invalid tool name or arguments") }
    self.id = id
    self.name = name
    self.args = args
  }

  var kind: String {
    switch name {
    case "read_file", "list_files", "reopen", "read_pdf", "context": return "read"
    case "tool_search", "web_search", "search", "documents", "recall": return "search"
    case "fetch", "download": return "fetch"
    case "execute", "repl", "run_tests", "check_js", "spawn", "ask": return "execute"
    default: return "edit"
    }
  }
  var title: String {
    let details = [
      "query", "url", "path", "page", "command", "code", "check", "key", "number", "name", "to",
      "action", "task",
    ]
    .compactMap {
      args[$0]
    }
    let label =
      (worker.map { "[" + $0 + "] " } ?? "") + (name == "web_search" ? "Search Bing" : name)
    let text = ([label] + details).joined(separator: " ")
    return String(
      text.unicodeScalars.map { scalar in
        if CharacterSet.controlCharacters.contains(scalar)
          || scalar.properties.generalCategory == .format
        {
          return Character(" ")
        }
        return Character(scalar)
      })
  }

}

struct Workspace {
  let root: URL
  static let sources = ["Sources/Windows/Clock.swift", "Sources/Windows/Window.swift"]
  static let tests = "Tests/WindowsTests/WindowTests.swift"
  static let files = sources + [tests]

  init(directory: URL, parent: URL) throws {
    let path = directory.standardizedFileURL.resolvingSymlinksInPath()
    guard
      path.deletingLastPathComponent().path
        == parent.standardizedFileURL.resolvingSymlinksInPath().path
    else { throw Failure("Outside the authorized fixture directory") }
    root = path
    _ = try revision()
  }

  func read(_ path: String) throws -> String {
    guard Self.files.contains(path) else { throw Failure("File outside fixture allowlist") }
    let url = root.appendingPathComponent(path)
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    guard url.resolvingSymlinksInPath().path == url.path,
      attrs[.type] as? FileAttributeType == .typeRegular,
      attrs[.referenceCount] as? Int == 1, (attrs[.size] as? Int ?? Int.max) <= 32768
    else { throw Failure("Unsafe or oversized file") }
    return try String(contentsOf: url, encoding: .utf8)
  }

  func revision() throws -> [String: String] {
    try Dictionary(uniqueKeysWithValues: Self.files.map { ($0, digest(Data(try read($0).utf8))) })
  }

  func replacement(_ call: Call) throws -> (String, String) {
    guard let path = call.args["path"], Self.sources.contains(path) else {
      throw Failure("Only sources are editable")
    }
    let current = try read(path)
    let updated: String
    if let content = call.args["content"] {
      updated = content
    } else {
      guard let old = call.args["old"], !old.isEmpty, let new = call.args["replacement"],
        current.components(separatedBy: old).count == 2
      else { throw Failure("Expected one exact match") }
      updated = current.replacingOccurrences(of: old, with: new)
    }
    guard updated.utf8.count <= 32768, updated != current else {
      throw Failure("Oversized or unchanged edit")
    }
    return (path, updated)
  }

  func test() async throws -> String {
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent(UUID().uuidString)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    guard let resolved = realpath(dir.path, nil) else {
      throw Failure("Cannot resolve temporary directory")
    }
    defer { free(resolved) }
    let actual = String(cString: resolved)
    let names = try Self.files.map { path in
      let name = URL(fileURLWithPath: path).lastPathComponent
      try read(path).write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
      return name
    }
    let developer = "/Applications/Xcode.app/Contents/Developer"
    let bin = developer + "/Toolchains/XcodeDefault.xctoolchain/usr/bin"
    let profile = """
      (version 1)
      (deny default)
      (allow file-read-metadata file-map-executable sysctl-read)
      (allow file-read* (literal "/") (subpath "/usr") (subpath "/System") (subpath "/dev")
          (subpath "/private/etc") (subpath "/private/var/db") (subpath (param "ROOT")))
      (allow file-write* (literal "/dev/null"))
      """
    let compiler =
      profile + """
        (allow process* mach-lookup ipc-posix*)
        (allow file-read* (subpath "/Applications/Xcode.app") (subpath "/bin") (subpath "/Library/Developer"))
        (allow file-write* (subpath (param "ROOT")))
        """
    let executable = dir.appendingPathComponent("check").path
    for compile in [true, false] {
      try Task.checkCancellation()
      let process = Process()
      process.currentDirectoryURL = dir
      process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
      let command =
        compile
        ? [bin + "/swiftc", "-module-cache-path", dir.path + "/modules"] + names + [
          "-o", executable,
        ] : [executable]
      let policy = compile ? compiler : profile + "(allow process-exec (literal (param \"EXE\")))"
      process.arguments =
        ["-D", "ROOT=" + actual, "-D", "EXE=" + actual + "/check", "-p", policy] + command
      process.environment = [
        "DEVELOPER_DIR": developer, "CFFIXED_USER_HOME": dir.path,
        "CLANG_MODULE_CACHE_PATH": dir.path + "/modules", "HOME": dir.path, "TMPDIR": dir.path,
        "PATH": bin + ":/usr/bin:/bin",
        "SDKROOT": developer + "/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk",
      ]
      process.standardInput = FileHandle.nullDevice
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let reader = Task.detached {
        var data = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 4096), !chunk.isEmpty {
          data.append(chunk.prefix(8192 - data.count))
        }
        return String(decoding: data, as: UTF8.self)
      }
      let deadline = ContinuousClock.now.advanced(by: .seconds(compile ? 35 : 5))
      while process.isRunning {
        if Task.isCancelled || ContinuousClock.now >= deadline {
          kill(process.processIdentifier, SIGKILL)
          process.waitUntilExit()
          try Task.checkCancellation()
          throw Failure("Test command timed out")
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
      let output = try await reader.value
      if !compile || process.terminationStatus != 0 {
        return (compile ? "compiler " : "test ") + "exit \(process.terminationStatus)\n"
          + String(output.prefix(2000))
      }
    }
    throw Failure("Missing test result")
  }
}
