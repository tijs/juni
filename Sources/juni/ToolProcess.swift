import Foundation

/// A fixed executable and argument vector, never a shell. Drain output while
/// the process runs, and kill only the child we own on cancellation or timeout.
enum ToolProcess {
  static func run(
    _ binary: String, _ arguments: [String], input: Data = Data(),
    limit: Int, seconds: Int, memoryLimit: UInt64? = nil
  ) async throws -> Data {
    try Task.checkCancellation()
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: binary)
    proc.arguments = arguments
    proc.currentDirectoryURL = URL(fileURLWithPath: "/")
    proc.environment = ["HOME": "/var/empty", "PATH": "/usr/bin:/bin", "LC_ALL": "C"]
    let out = Pipe()
    proc.standardOutput = out
    proc.standardError = FileHandle.nullDevice
    let source = Pipe()
    proc.standardInput = source
    try proc.run()
    let writer = Task.detached {
      let handle = source.fileHandleForWriting
      defer { try? handle.close() }
      _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
      if !input.isEmpty { try handle.write(contentsOf: input) }
    }
    let reader = Task.detached {
      let handle = out.fileHandleForReading
      defer { try? handle.close() }
      var data = Data()
      while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
        guard data.count + chunk.count <= limit else {
          throw Failure("Tool output exceeded the byte limit.")
        }
        data.append(chunk)
      }
      return data
    }
    defer {
      if proc.isRunning {
        kill(proc.processIdentifier, SIGKILL)
        proc.waitUntilExit()
      }
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while proc.isRunning {
      if let memoryLimit {
        var stats = proc_taskinfo()
        let size = Int32(MemoryLayout.size(ofValue: stats))
        if proc_pidinfo(proc.processIdentifier, PROC_PIDTASKINFO, 0, &stats, size) > 0,
          stats.pti_resident_size > memoryLimit
        {
          throw Failure("Tool exceeded its memory limit.")
        }
      }
      guard ContinuousClock.now < deadline else { throw Failure("Tool timed out.") }
      try await Task.sleep(for: .milliseconds(25))
    }
    try Task.checkCancellation()
    let data = try await reader.value
    guard proc.terminationStatus == 0 else {
      throw Failure("Tool failed (exit \(proc.terminationStatus)).")
    }
    try await writer.value
    return data
  }
}
