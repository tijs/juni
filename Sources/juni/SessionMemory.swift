import Foundation

/// Data only. No pending calls, executable state, write permissions or model roles.
struct SessionMemory: Codable {
  struct Entry: Codable {
    let number: Int
    let label: String
    let excerpt: String
    let versions: [String: String]
  }

  private(set) var entries = [Entry]()
  private var next = 1
  private(set) var unavailable = Set<String>()

  // Save only withdrawals that affect retained excerpts. On resume this
  // overrides earlier receipts until another approved observation.
  func snapshot(known: [String: String]) -> Self {
    var copy = self
    copy.unavailable = Set(entries.flatMap { $0.versions.keys }.filter { known[$0] == "unavailable" })
    return copy
  }

  var plan: WorkPlan?
  var team = Intercom()
  private(set) var notes = [String: String]()
  var activeNotes: String {
    notes.keys.sorted().map { key in key + " = " + (notes[key] ?? "") }.joined(separator: "\n")
  }

  mutating func remember(_ key: String, text: String) throws -> String {
    guard !key.isEmpty, key.utf8.count <= 32,
      key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 240,
      notes[key] != nil || notes.count < 6
    else {
      throw Failure("Use up to six named notes with a short key and up to 240 bytes of text.")
    }
    notes[key] = text
    record("Note " + key, text: text)
    return "Kept " + key + " in working memory."
  }

  mutating func forget(_ key: String) throws -> String {
    guard notes.removeValue(forKey: key) != nil else { throw Failure("No such active note.") }
    return "Unpinned " + key + ". Earlier excerpts remain historical."
  }

  static func bounded(_ value: String, _ limit: Int) -> String {
    if value.utf8.count <= limit { return value }
    return String(decoding: value.utf8.prefix(limit - 20), as: UTF8.self) + " [excerpt]"
  }

  mutating func record(_ label: String, text: String, versions: [String: String] = [:]) {
    guard !text.isEmpty else { return }
    entries.append(
      Entry(
        number: next, label: Self.bounded(label, 180), excerpt: Self.bounded(text, 3000),
        versions: versions))
    next += 1
    while entries.count > 64 { entries.removeFirst() }
  }

  var index: String {
    entries.suffix(6).map { item in
      let note = ["Question", "Answer"].contains(item.label) ? ": " + item.excerpt : ""
      return "#\(item.number) " + Self.bounded(item.label + note, 180)
    }.joined(separator: "\n")
  }

  private func changes(_ item: Entry, known: [String: String]) -> String {
    let changed = item.versions.keys.sorted().filter {
      known[$0] != nil && known[$0] != item.versions[$0]
    }
    return changed.isEmpty ? "" : "Known changes: " + changed.joined(separator: ", ") + ". "
  }

  func recall(_ query: String, known: [String: String] = [:]) throws -> String {
    guard query.utf8.count <= 256 else { throw Failure("Use a short memory query.") }
    let wanted = Set(LineSearch.tokens(query))
    var matches = [(Int, Entry)]()
    for entry in entries.reversed() {
      let terms = Set(LineSearch.tokens(entry.label + " " + entry.excerpt))
      let score = wanted.intersection(terms).count
      if wanted.isEmpty || score > 0 { matches.append((score, entry)) }
    }
    matches.sort { lhs, rhs in lhs.0 == rhs.0 ? lhs.1.number > rhs.1.number : lhs.0 > rhs.0 }
    guard !matches.isEmpty else { return "No matching history in this session." }
    return "Earlier records, not current facts. Reopen by number.\n"
      + matches.prefix(6).map {
        let item = $0.1
        return "#\(item.number) \(item.label)\n"
          + Self.bounded(changes(item, known: known), 180) + Self.bounded(item.excerpt, 180)
      }.joined(separator: "\n")
  }

  func reopen(_ id: String, known: [String: String]) throws -> String {
    guard let number = Int(id.hasPrefix("#") ? String(id.dropFirst()) : id),
      let item = entries.first(where: { $0.number == number })
    else {
      throw Failure("Unknown history number. Use recall to find earlier results.")
    }
    let notice = changes(item, known: known)
    return "Historical record #\(number). " + notice
      + "Check current sources before relying on this.\n" + item.excerpt
  }
}

/// Only an explicit user command can save or open a checkpoint. Bind it to
/// the directory identity as well as the path so replacement folders fail closed.
struct SessionStore {
  let directory: URL
  let projectID: String

  init(directory: URL, projectID: String) {
    self.directory = directory.appendingPathComponent(projectID, isDirectory: true)
    self.projectID = projectID
  }

  private struct Record: Codable {
    let schema: Int
    let project: String
    let memory: SessionMemory
  }

  // Check the exact bytes that were saved. Re-encoding dates or dictionary
  // keys could otherwise change the digest across OS versions.
  private struct Envelope: Codable {
    let schema: Int
    let payload: Data
    let sha256: String
  }

  private func location(_ name: String) throws -> URL {
    guard (1...48).contains(name.utf8.count),
      name.utf8.allSatisfy({
        (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
      })
    else {
      throw Failure("Use a short name with lowercase letters, digits, hyphens or underscores.")
    }
    return directory.appendingPathComponent(name + ".json")
  }

  private func verifyDirectory() throws {
    var info = stat()
    guard lstat(directory.path, &info) == 0, info.st_uid == getuid(),
      info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0
    else {
      throw Failure("Expected a private checkpoint directory in this project’s store.")
    }
  }

  func names() throws -> [String] {
    guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
    try verifyDirectory()
    return try FileManager.default.contentsOfDirectory(atPath: directory.path).compactMap { file in
      guard file.hasSuffix(".json") else { return nil }
      let name = String(file.dropLast(5))
      return (try? location(name)) == nil ? nil : name
    }.sorted()
  }

  func remove(_ name: String) throws {
    _ = try load(name)
    let target = try location(name)
    guard unlink(target.path) == 0 else { throw Failure("Could not remove checkpoint.") }
  }

  func save(_ memory: SessionMemory, name: String) throws {
    let target = try location(name)
    guard !memory.entries.isEmpty else { throw Failure("There is no work to save yet.") }
    // Older readers ignore unknown memory fields on resave. Keep the
    // checksum envelope unchanged, but require a newer record reader
    // when discarding a withdrawal would revive stale evidence.
    let version = memory.unavailable.isEmpty ? 2 : 3
    let payload = try JSONEncoder().encode(
      Record(schema: version, project: projectID, memory: memory))
    let bytes = try JSONEncoder().encode(
      Envelope(schema: 2, payload: payload, sha256: digest(payload)))
    guard bytes.count <= 2 * 1024 * 1024 else { throw Failure("Checkpoint is too large.") }
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try verifyDirectory()
    let temp = directory.appendingPathComponent(".tmp-" + UUID().uuidString)
    let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Failure("Cannot create checkpoint.") }
    defer {
      close(fd)
      unlink(temp.path)
    }
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    try output.write(contentsOf: bytes)
    try output.synchronize()
    try Task.checkCancellation()
    guard renameatx_np(AT_FDCWD, temp.path, AT_FDCWD, target.path, UInt32(RENAME_EXCL)) == 0 else {
      throw Failure("Cannot save. Use a new checkpoint name.")
    }
  }

  func load(_ name: String) throws -> SessionMemory {
    let target = try location(name)
    try verifyDirectory()
    let fd = open(target.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw Failure("No such checkpoint in this project.") }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
      info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size > 0,
      info.st_size <= 2 * 1024 * 1024
    else {
      throw Failure("Expected a private checkpoint.")
    }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    guard let bytes = try input.read(upToCount: 2 * 1024 * 1024 + 1), bytes.count == info.st_size
    else { throw Failure("Incomplete checkpoint.") }
    let payload: Data
    let supported: ClosedRange<Int>
    if let wrapped = try? JSONDecoder().decode(Envelope.self, from: bytes) {
      guard wrapped.schema == 2, digest(wrapped.payload) == wrapped.sha256 else {
        throw Failure("Checkpoint checksum failed.")
      }
      payload = wrapped.payload
      supported = 2...3
    } else {
      payload = bytes
      supported = 1...1
    }
    guard let record = try? JSONDecoder().decode(Record.self, from: payload),
      supported.contains(record.schema),
      record.schema != 3 || !record.memory.unavailable.isEmpty,
      record.project == projectID, record.memory.valid
    else { throw Failure("Invalid or incompatible checkpoint.") }
    return record.memory
  }
}

extension SessionMemory {
  var valid: Bool {
    guard unavailable.isSubset(of: Set(entries.flatMap { $0.versions.keys })),
      notes.count <= 6,
      notes.allSatisfy({ $0.key.utf8.count <= 32 && $0.value.utf8.count <= 240 }),
      (1...64).contains(entries.count), next > entries.count, next < Int.max / 2
    else {
      return false
    }
    return entries.enumerated().allSatisfy { i, entry in
      entry.number == next - entries.count + i && entry.label.utf8.count <= 180
        && entry.excerpt.utf8.count <= 3000
        && entry.versions.count <= 64
        && entry.versions.allSatisfy { name, hash in
          (try? ProjectFiles.components(name)) != nil && hash.utf8.count == 64
            && hash.allSatisfy(\.isHexDigit)
        }
    }
  }
}

extension SessionMemory {
  // Early development checkpoints predate the optional plan, team and pins.
  enum CodingKeys: String, CodingKey { case entries, next, plan, notes, team, unavailable }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    entries = try c.decode([Entry].self, forKey: .entries)
    next = try c.decode(Int.self, forKey: .next)
    unavailable = try c.decodeIfPresent(Set<String>.self, forKey: .unavailable) ?? []
    notes = try c.decodeIfPresent([String: String].self, forKey: .notes) ?? [:]
    plan = try c.decodeIfPresent(WorkPlan.self, forKey: .plan)
    team = try c.decodeIfPresent(Intercom.self, forKey: .team) ?? Intercom()
  }

  // Pins are attached to each request from the current state. Keeping a
  // second copy in the restored transcript would freeze their old values.
  var restoredHistory: String {
    var copy = self
    copy.notes.removeAll()
    return copy.handoff
  }

  var overview: String {
    [plan?.summary, activeNotes, team.members.isEmpty ? nil : team.directory, index]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
  }
}
