import Foundation
import JavaScriptCore

struct ScriptError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

enum LocalCompute {
  // Process only the supplied bytes. No shell, user-controlled flags or path arguments.
  static let programs: [String: [String]] = [
    "wc": ["/usr/bin/wc"], "wc -l": ["/usr/bin/wc", "-l"], "wc -w": ["/usr/bin/wc", "-w"],
    "sort": ["/usr/bin/sort"], "sort -n": ["/usr/bin/sort", "-n"],
    "sort -u": ["/usr/bin/sort", "-u"],
    "uniq": ["/usr/bin/uniq"], "uniq -c": ["/usr/bin/uniq", "-c"],
    "head": ["/usr/bin/head"], "tail": ["/usr/bin/tail"],
    "date": ["/bin/date"], "uname -m": ["/usr/bin/uname", "-m"], "sw_vers": ["/usr/bin/sw_vers"],
  ]

  static func sandbox(_ path: String) throws -> [String] {
    // Foundation can shorten /private/var to /var. The sandbox compares
    // literal paths against the kernel's resolved executable path.
    guard path.hasPrefix("/"), !path.utf8.contains(0), let resolved = realpath(path, nil) else {
      throw Failure("Cannot resolve sandbox executable.")
    }
    defer { free(resolved) }
    guard let executable = String(validatingCString: resolved) else {
      throw Failure("Invalid sandbox executable path.")
    }
    return [
      "-D", "EXE=" + executable, "-p",
      """
      (version 1)
      (deny default)
      (allow process-exec (literal (param "EXE")))
      (allow file-read-metadata file-map-executable sysctl-read)
      (allow file-read* (literal "/") (subpath "/private/var/db/dyld") (literal (param "EXE")) (subpath "/usr/lib") (subpath "/System")
        (literal "/dev/null") (literal "/dev/urandom") (literal "/private/etc/localtime")
        (subpath "/private/var/db/timezone"))
      """, executable,
    ]
  }

  static func execute(_ command: String, input: String) async throws -> String {
    guard let argv = programs[command], let exe = argv.first,
      input.utf8.count <= ProjectFiles.textLimit
    else {
      throw Failure("Use an allowed command and at most 256 KiB of input.")
    }
    // Commands that never read stdin can exit before a pipe write completes.
    // head only needs the first ten lines.
    var stdin = Data(input.utf8)
    if ["date", "uname -m", "sw_vers"].contains(command) {
      stdin = Data()
    } else if command == "head" {
      var count = 0
      for i in stdin.indices where stdin[i] == 10 {
        count += 1
        if count == 10 {
          stdin = stdin.prefix(i + 1)
          break
        }
      }
    }
    let bytes = try await ToolProcess.run(
      "/usr/bin/sandbox-exec", sandbox(exe) + argv.dropFirst(), input: stdin,
      limit: ProjectFiles.textLimit, seconds: 4)
    return String(decoding: bytes, as: UTF8.self)
  }

  @MainActor static func check(
    _ source: String, expression: String,
    binary: String = Bundle.main.executableURL!.resolvingSymlinksInPath().path
  ) async throws {
    let worker = Calculator(binary: binary)
    defer { worker.stop() }
    // Separate scripts keep the assertion independent of trailing source comments.
    _ = try await worker.evaluate(source + "\n;void 0", input: "")
    let verdict = try await worker.evaluate("(\n" + expression + "\n) === true", input: "")
    guard verdict == "true" else {
      throw Failure("The supplied check did not return Boolean true.")
    }
  }

  // This child receives strings only. It never installs a JS-to-host callback.
  static func worker() {
    var core = rlimit(rlim_cur: 0, rlim_max: 0)
    _ = setrlimit(RLIMIT_CORE, &core)
    guard let context = JSContext() else { return }
    while let line = readLine() {
      autoreleasepool {
        guard let args = try? JSONDecoder().decode([String: String].self, from: Data(line.utf8)),
          let code = args["code"], let input = args["input"]
        else { return }
        context.exception = nil
        context.setObject(input, forKeyedSubscript: "input" as NSString)
        if let last = args["last"] {
          context.setObject(last, forKeyedSubscript: "last" as NSString)
        }
        var rows = input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(
          String.init)
        if rows.last == "" { rows.removeLast() }
        context.setObject(rows, forKeyedSubscript: "lines" as NSString)
        let value = context.evaluateScript(code)
        let result = value?.toString() ?? "undefined"
        let error = context.exception?.toString()
        let oversized = result.utf8.count > ProjectFiles.textLimit
        let output =
          error ?? (oversized ? "REPL result exceeds 256 KiB. Return a smaller value." : result)
        let packet = [
          "status": error == nil && !oversized ? "ok" : "error",
          "output": String(decoding: output.utf8.prefix(ProjectFiles.textLimit), as: UTF8.self),
        ]
        guard var bytes = try? JSONEncoder().encode(packet) else { return }
        bytes.append(10)
        FileHandle.standardOutput.write(bytes)
      }
    }
  }
}

@MainActor
final class Calculator {
  private let proc = Process()
  private let source = Pipe()
  private let output = Pipe()
  private let binary: String

  init(binary: String = Bundle.main.executableURL!.resolvingSymlinksInPath().path) {
    self.binary = binary
  }

  func stop() {
    if proc.isRunning {
      kill(proc.processIdentifier, SIGKILL)
      proc.waitUntilExit()
    }
  }

  private func start() throws {
    proc.currentDirectoryURL = URL(fileURLWithPath: "/")
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    proc.arguments = try LocalCompute.sandbox(binary) + ["--js-worker"]
    proc.environment = ["HOME": "/var/empty", "JSC_useJIT": "false", "PATH": "/usr/bin:/bin"]
    proc.standardInput = source
    proc.standardOutput = output
    proc.standardError = FileHandle.nullDevice
    try proc.run()
    for fd in [
      source.fileHandleForWriting.fileDescriptor, output.fileHandleForReading.fileDescriptor,
    ] {
      guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
        stop()
        throw Failure("Cannot supervise calculator.")
      }
    }
  }

  func evaluate(_ code: String, input: String, last: String? = nil) async throws -> String {
    if proc.processIdentifier == 0 { try start() }
    var request = ["code": code, "input": input]
    request["last"] = last
    var packet = try JSONEncoder().encode(request)
    packet.append(10)
    var offset = 0
    var buffer = Data()
    var bytes = [UInt8](repeating: 0, count: 32768)
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    do {
      while proc.isRunning {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw Failure("REPL timed out. State reset.") }
        var stats = proc_taskinfo()
        let size = Int32(MemoryLayout.size(ofValue: stats))
        let count = proc_pidinfo(proc.processIdentifier, PROC_PIDTASKINFO, 0, &stats, size)
        if count > 0 {
          let rss = stats.pti_resident_size
          guard rss < 256 * 1024 * 1024 else { throw Failure("REPL memory limit. State reset.") }
        }
        if offset < packet.count {
          let n = packet.withUnsafeBytes { raw in
            Darwin.write(
              source.fileHandleForWriting.fileDescriptor, raw.baseAddress! + offset,
              raw.count - offset)
          }
          if n > 0 { offset += n } else if errno != EAGAIN && errno != EINTR { break }
        }
        let n = Darwin.read(output.fileHandleForReading.fileDescriptor, &bytes, bytes.count)
        if n > 0 {
          buffer.append(contentsOf: bytes.prefix(n))
          guard buffer.count <= 2 * 1024 * 1024 else {
            throw Failure("REPL output limit. State reset.")
          }
          if buffer.last == 10 {
            let response = try JSONDecoder().decode([String: String].self, from: buffer)
            guard response["status"] == "ok", let value = response["output"] else {
              let reason = String((response["output"] ?? "JavaScript error").prefix(350))
              throw ScriptError(
                message: reason
                  + ". The session is still open."
              )
            }
            return value
          }
        } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
          break
        }
        try await Task.sleep(for: .milliseconds(8))
      }
      throw Failure("REPL worker stopped. State reset.")
    } catch let error as ScriptError {
      throw error
    } catch {
      stop()
      throw error
    }
  }
}
