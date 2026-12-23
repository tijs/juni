import Darwin
import Foundation

/// A question and the coordinates of the passages used to answer it.
/// Opening state can never select a directory. The caller must supply it again.
struct DocumentCheckpoint: Codable {
  let schema: Int
  let project: String
  let input: DocumentLookup
  let sources: [String: String]
  let references: [String: [Int]]
  let complete: Bool
  // Legacy selection flags preserve checksums of earlier research checkpoints.
  let supplemented: Bool?
  let distinctive: Bool?
  let rebuild: Bool?

  init(
    project: URL, input: DocumentLookup, snapshot: DocumentLibrary, result: Selection,
    rebuild: Bool = false
  ) {
    self.rebuild = rebuild ? true : nil
    self.distinctive = nil
    self.supplemented = nil
    self.schema = 1
    self.project = project.resolvingSymlinksInPath().standardizedFileURL.path
    self.input = input
    self.sources = snapshot.versions
    self.references = Dictionary(grouping: result.passages, by: \.source).mapValues {
      $0.map(\.line)
    }
    self.complete = result.complete
  }

  private struct Record: Codable {
    let state: DocumentCheckpoint
    let sha256: String
  }

  private var checksum: String {
    get throws {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      return digest(try encoder.encode(self))
    }
  }

  func save(_ target: URL) throws {
    let parent = target.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
      .path
    guard parent != project, !parent.hasPrefix(project + "/") else {
      throw Failure("Keep the checkpoint outside the read-only project")
    }
    let bytes = try JSONEncoder().encode(Record(state: self, sha256: try checksum))
    guard bytes.count <= 65536 else { throw Failure("Checkpoint too large") }
    // Exclusive create prevents an interrupted run from replacing an existing record.
    // The next load rejects incomplete writes.
    let fd = open(target.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Failure("Choose a new checkpoint file") }
    defer { close(fd) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    try file.write(contentsOf: bytes)
    try file.synchronize()
  }

  static func load(_ target: URL, project: URL) throws -> DocumentCheckpoint {
    let fd = open(target.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Failure("Cannot open checkpoint") }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
      info.st_uid == getuid(),
      info.st_size > 0, info.st_size <= 65536, info.st_mode & 0o077 == 0
    else {
      throw Failure("Expected a private checkpoint file")
    }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    let bytes = try file.read(upToCount: 65537) ?? Data()
    guard bytes.count == info.st_size,
      let record = try? JSONDecoder().decode(Record.self, from: bytes),
      record.state.schema == 1,
      record.state.project == project.resolvingSymlinksInPath().standardizedFileURL.path,
      try record.state.checksum == record.sha256
    else { throw Failure("Invalid checkpoint or wrong project") }
    return record.state
  }
}

struct Selection {
  let passages: [Passage]
  let complete: Bool
  let reused: [String]
  let searched: Int
}

@MainActor
enum DocumentCommand {
  static func run(_ args: [String]) async throws {
    func input<T: Decodable>(_ type: T.Type) throws -> T {
      guard let line = readLine(), line.utf8.count <= 65536 else {
        throw Failure("Expected a document request")
      }
      return try JSONDecoder().decode(type, from: Data(line.utf8))
    }
    if args.count == 1 {
      try await input(DocumentQuestion.self).answer()
      return
    }
    guard args.count >= 3, args[1] == "--project" else {
      throw Failure("Expected --project DIRECTORY")
    }
    let project = URL(fileURLWithPath: args[2], isDirectory: true)
    var save: URL?
    var resume: URL?
    var inspect = false
    var ranking: DocumentLibrary.Ranking?
    var i = 3
    while i < args.count {
      if args[i] == "--inspect", !inspect {
        inspect = true
        i += 1
        continue
      }
      guard i + 1 < args.count else { throw Failure("Missing checkpoint path") }
      let url = URL(fileURLWithPath: args[i + 1])
      switch args[i] {
      case "--rank" where ranking == nil:
        guard let value = DocumentLibrary.Ranking(rawValue: args[i + 1]) else {
          throw Failure(
            "Expected count, idf, diverse, coverage, fit or balanced"
          )
        }
        ranking = value
      case "--save" where save == nil: save = url
      case "--resume" where resume == nil: resume = url
      default: throw Failure("Unexpected document option")
      }
      i += 2
    }
    let previous = try resume.map { try DocumentCheckpoint.load($0, project: project) }
    let query = try previous?.input ?? input(DocumentLookup.self)
    let selectedRanking = ranking ?? .defaultRanking
    let started = Date()
    let library = try DocumentLibrary(project)
    let result = try library.select(
      for: query.question, previous: previous, ranking: selectedRanking,
      extra: LineSearch.cues(query.instructions))
    let prepared = DocumentQuestion(
      question: query.question + "\n" + query.instructions, passages: result.passages)
    let state = DocumentCheckpoint(
      project: project, input: query, snapshot: library, result: result,
      rebuild: selectedRanking.rebuilds)
    let lookup: Object = [
      "ranking": selectedRanking.rawValue,
      "scanned_lines": result.searched, "reused": result.reused, "complete": result.complete,
      "changed": previous.map { old in
        library.versions.filter { old.sources[$0.key] != $0.value }.keys.sorted()
      } ?? [],
      "removed": previous.map { old in
        old.sources.keys.filter { library.versions[$0] == nil }.sorted()
      } ?? [],
      "lookup_seconds": Date().timeIntervalSince(started),
    ]
    try await prepared.answer(
      project: project, snapshot: library.versions, lookup: lookup, inspect: inspect
    ) {
      if let save { try state.save(save) }
    }
  }
}
