import Foundation

/// Optional on-demand Glimmer server. Discovery and local checkpoint commands
/// never load a model. An existing compatible service remains externally owned.
@MainActor
enum MeiHost {
  nonisolated static let model = "glimmer-1.5-iq3"
  nonisolated static let launchArguments = [
    "--model", "muse-glimmer-1.5-mlx", "--served-model-id", model, "--port", "18241",
    "--context-cap", "8192", "--max-tokens", "2048", "--reasoning-effort", "low",
  ]
  static let address = URL(string: "http://127.0.0.1:18241/v1/mei/status")!
  static let home = FileManager.default.homeDirectoryForCurrentUser
  static let root = home.appendingPathComponent(".local/share/juni/runtime")
  static let idle: TimeInterval = 300

  struct Service: Decodable {
    struct Scheduler: Decodable {
      let activeGenerations: Int
      let queueDepth: Int
      let admitted: Int
    }
    let model: String
    let contextCap: Int
    let scheduler: Scheduler
    func validate() throws {
      guard model == MeiHost.model, contextCap >= 8192 else {
        throw Failure(
          "A different model or a smaller context is active on port 18241. Juni left that service running."
        )
      }
    }
  }

  static func status() async throws -> Service.Scheduler? {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.timeoutIntervalForRequest = 3
    let session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    do {
      let (bytes, response) = try await session.bytes(from: address)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw Failure("Expected Mei on port 18241.")
      }
      var data = Data()
      for try await byte in bytes.prefix(65536) { data.append(byte) }
      guard let service = try? JSONDecoder().decode(Service.self, from: data) else {
        throw Failure("Unrecognized service on port 18241.")
      }
      try service.validate()
      return service.scheduler
    } catch let error as URLError where error.code == .cannotConnectToHost { return nil }
  }

  static func lock(_ url: URL) throws -> FileHandle {
    let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
    guard fd >= 0 else { throw Failure("Cannot open inference lock.") }
    let lease = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_nlink == 1,
      info.st_mode & S_IFMT == S_IFREG,
      flock(fd, LOCK_EX | LOCK_NB) == 0
    else { throw Failure("Local inference is busy. Try again when it is free.") }
    return lease
  }

  static func memory() throws -> UInt64 {
    var pressure: Int32 = 0
    var size = MemoryLayout.size(ofValue: pressure)
    guard sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) == 0,
      pressure == 1
    else {
      throw Failure("Memory pressure is elevated or unavailable.")
    }
    var swap = xsw_usage()
    size = MemoryLayout.size(ofValue: swap)
    guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 else {
      throw Failure("Cannot check swap use.")
    }
    return swap.xsu_used
  }

  static func prepare() throws {
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var info = stat()
    guard lstat(root.path, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR,
      info.st_mode & 0o077 == 0
    else {
      throw Failure("Expected a private Juni runtime folder.")
    }
  }

  static func ensure() async throws {
    try Task.checkCancellation()
    try prepare()
    try Data().write(to: root.appendingPathComponent("activity"), options: .atomic)
    if try await status() != nil { return }
    let start = try lock(root.appendingPathComponent("start.lock"))
    defer { try? start.close() }
    if try await status() != nil { return }
    try Task.checkCancellation()
    let helper = Process()
    helper.executableURL = Bundle.main.executableURL
    helper.arguments = ["--serve-glimmer"]
    helper.currentDirectoryURL = root
    helper.environment = [
      "HOME": home.path, "PATH": "/usr/bin:/bin:/opt/homebrew/bin",
      "TMPDIR": FileManager.default.temporaryDirectory.path,
    ]
    helper.standardInput = FileHandle.nullDevice
    helper.standardOutput = FileHandle.nullDevice
    let log = root.appendingPathComponent("startup.log")
    try Data().write(to: log, options: .atomic)
    helper.standardError = try FileHandle(forWritingTo: log)
    try helper.run()
    for _ in 0..<180 {
      try await Task.sleep(for: .milliseconds(500))
      guard helper.isRunning else {
        let detail = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        throw Failure("Mei startup failed. " + String(detail.suffix(450)))
      }
      if try await status() != nil { return }
    }
    throw Failure("Mei startup timed out. Check " + log.path)
  }

  static func serve() async throws {
    try prepare()
    let leases = [
      try lock(URL(fileURLWithPath: "/private/tmp/mei-frontier-host-\(getuid()).lock")),
      try lock(
        FileManager.default.temporaryDirectory.appendingPathComponent(
          "local-model-bench-pi-coding.lock")),
    ]
    defer { for lease in leases { try? lease.close() } }
    guard try await status() == nil else { return }
    let list = try await ToolProcess.run(
      "/bin/ps", ["-axo", "comm="], limit: 2 * 1024 * 1024, seconds: 4)
    for line in String(decoding: list, as: UTF8.self).split(whereSeparator: \.isNewline) {
      let name = (String(line).trimmingCharacters(in: .whitespaces) as NSString).lastPathComponent
        .lowercased()
      guard !["mei", "llama-server", "ollama", "cocore"].contains(name) else {
        throw Failure("Another local inference process is running.")
      }
    }
    guard ProcessInfo.processInfo.physicalMemory >= 32 * 1024 * 1024 * 1024 else {
      throw Failure("Automatic Glimmer startup requires 32 GiB of unified memory.")
    }
    var low = try memory()
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/mei")
    proc.arguments = launchArguments
    proc.currentDirectoryURL = root
    proc.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/opt/homebrew/bin"]
    proc.standardInput = FileHandle.nullDevice
    let log = root.appendingPathComponent("mei.log")
    try Data().write(to: log, options: .atomic)
    let output = try FileHandle(forWritingTo: log)
    proc.standardOutput = output
    proc.standardError = output
    try proc.run()
    defer {
      if proc.isRunning {
        proc.terminate()
        for _ in 0..<100 where proc.isRunning { usleep(100000) }
        if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
        proc.waitUntilExit()
      }
    }
    let started = ContinuousClock.now
    var last = started
    var count = 0
    var growth = 0
    while proc.isRunning {
      let swap = try memory()
      low = min(swap, low)
      growth = swap - low >= 64 * 1024 * 1024 ? growth + 1 : 0
      guard growth < 3, swap - low < 256 * 1024 * 1024 else {
        throw Failure("Stopped Juni's Mei process because swap use increased.")
      }
      try await Task.sleep(for: .seconds(1))
      do {
        if let state = try await status() {
          if state.activeGenerations > 0 || state.queueDepth > 0 || state.admitted != count {
            last = .now
            count = state.admitted
          } else if ContinuousClock.now - last >= .seconds(idle) {
            let time = try root.appendingPathComponent("activity").resourceValues(forKeys: [
              .contentModificationDateKey
            ]).contentModificationDate
            if Date().timeIntervalSince(time ?? .distantPast) >= idle { return }
          }
        } else if ContinuousClock.now - started > .seconds(90) {
          throw Failure("Mei did not start in time.")
        }
      } catch let error as URLError where error.code == .timedOut { continue }
    }
    throw Failure("Mei exited. Check " + log.path)
  }
}
