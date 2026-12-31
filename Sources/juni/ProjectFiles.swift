import Foundation

/// Pin the root for the lifetime of the ACP session. Descend using directory
/// descriptors so that symlinks are never followed, even between operations.
final class ProjectFiles {
  private let root: Int32
  static let textLimit = 256 * 1024
  static let downloadLimit = 32 * 1024 * 1024

  init(_ directory: URL) throws {
    let path = directory.standardizedFileURL.resolvingSymlinksInPath().path
    guard !path.isEmpty, path != "/" else { throw Failure("Open a project folder first.") }
    root = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    guard root >= 0 else { throw Failure("Cannot open the project directory.") }
  }

  func projectID(_ directory: URL) throws -> String {
    var info = stat()
    guard fstat(root, &info) == 0 else { throw Failure("Project unavailable.") }
    let path = directory.standardizedFileURL.resolvingSymlinksInPath().path
    return digest(Data("\(info.st_dev):\(info.st_ino):\(path)".utf8))
  }
  deinit { close(root) }

  static func components(_ path: String) throws -> [String] {
    // POSIX treats every slash byte as a separator, including next to a combining mark.
    let parts = path.utf8.split(separator: 47, omittingEmptySubsequences: false).map {
      String(decoding: $0, as: UTF8.self)
    }
    guard (1...24).contains(parts.count), path.utf8.count <= 1024,
      parts.allSatisfy({ part in
        !part.isEmpty && part.utf8.first != 46 && part.utf8.count <= 255 && !part.utf8.contains(58)
          && !part.utf8.contains(92)
          && !part.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
          })
      })
    else { throw Failure("Use a relative project path without hidden or parent components.") }
    return parts
  }

  private func descend(_ parts: [String]) throws -> Int32 {
    var fd = openat(root, ".", O_DIRECTORY | O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { throw Failure("Project unavailable.") }
    for name in parts {
      let next = openat(fd, name, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
      close(fd)
      guard next >= 0 else { throw Failure("Missing or linked directory: " + name) }
      fd = next
    }
    return fd
  }

  private func parent<T>(_ path: String, _ body: (Int32, String) throws -> T) throws -> T {
    var parts = try Self.components(path)
    let name = parts.removeLast()
    let fd = try descend(parts)
    defer { close(fd) }
    return try body(fd, name)
  }

  private func metadata(_ dir: Int32, _ name: String) throws -> stat? {
    var info = stat()
    guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
      if errno == ENOENT { return nil }
      throw Failure("Cannot inspect " + name)
    }
    return info
  }

  private func bytes(_ dir: Int32, _ name: String, limit: Int = ProjectFiles.textLimit) throws
    -> Data
  {
    guard let info = try metadata(dir, name), info.st_mode & S_IFMT == S_IFREG,
      info.st_nlink == 1, info.st_size <= limit
    else {
      throw Failure("Expected a regular, unlinked project file up to \(limit / 1024) KiB.")
    }
    let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw Failure("Could not read " + name) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var actual = stat()
    guard fstat(fd, &actual) == 0, actual.st_dev == info.st_dev, actual.st_ino == info.st_ino,
      actual.st_nlink == 1, actual.st_mode & S_IFMT == S_IFREG
    else { throw Failure("Source changed.") }
    let data = try handle.read(upToCount: limit + 1) ?? Data()
    guard data.count == info.st_size else { throw Failure("Source changed while reading.") }
    return data
  }

  func pdf(_ path: String) throws -> Data {
    guard path.lowercased().hasSuffix(".pdf") else { throw Failure("Use a .pdf file.") }
    return try parent(path) { try bytes($0, $1, limit: PDFText.limit) }
  }

  func read(_ path: String) throws -> String {
    let data = try parent(path) { try bytes($0, $1) }
    guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
      throw Failure("Expected UTF-8 text.")
    }
    return text
  }

  private func verifiedBytes(
    _ dir: Int32, _ name: String, expected: String, onStale: () -> Void
  ) throws -> Data {
    do {
      let data = try bytes(dir, name)
      guard digest(data) == expected else {
        throw Failure("File changed. Read it again before replacing it.")
      }
      return data
    } catch {
      onStale()
      throw error
    }
  }

  func edit(
    _ path: String, old: String, replacement: String, expected: String, onStale: () -> Void = {}
  ) throws -> (message: String, hash: String) {
    var data = try parent(path) {
      try verifiedBytes($0, $1, expected: expected, onStale: onStale)
    }
    let match = Data(old.utf8)
    guard !match.isEmpty, match != Data(replacement.utf8),
      let range = data.range(of: match),
      data.range(of: match, in: (range.lowerBound + 1)..<data.endIndex) == nil
    else {
      throw Failure(
        "Expected one exact change to the version you read. Reopen the file and check the match.")
    }
    data.replaceSubrange(range, with: replacement.utf8)
    guard data.count <= Self.textLimit else { throw Failure("Edited text exceeds 256 KiB.") }
    return try save(data, path: path, replacing: expected, onStale: onStale)
  }

  /// Replace only content the agent has actually read. Downloads never replace.
  func save(
    _ data: Data, path: String, replacing hash: String? = nil, onStale: () -> Void = {}
  ) throws -> (message: String, hash: String) {
    guard data.count <= Self.downloadLimit else { throw Failure("File too large.") }
    return try parent(path) { dir, name in
      let temp = ".juni-" + UUID().uuidString
      let fd = openat(dir, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
      guard fd >= 0 else { throw Failure("Cannot create a file in that directory.") }
      defer { unlinkat(dir, temp, 0) }
      defer { close(fd) }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
      try file.write(contentsOf: data)
      try file.synchronize()
      try Task.checkCancellation()
      if let hash {
        _ = try verifiedBytes(dir, name, expected: hash, onStale: onStale)
        guard let info = try metadata(dir, name),
          fchmod(fd, info.st_mode & 0o777) == 0
        else {
          throw Failure("File changed. Read it again before replacing it.")
        }
        guard renameat(dir, temp, dir, name) == 0 else { throw Failure("Replacement failed.") }
      } else {
        guard renameatx_np(dir, temp, dir, name, UInt32(RENAME_EXCL)) == 0 else {
          throw Failure("Cannot create file. Choose a new name or read existing text first.")
        }
      }
      let hash = digest(data)
      return ("Saved \(path) (\(data.count) bytes, SHA-256 \(hash)).", hash)
    }
  }

  func list(_ path: String, limit: Int = 200) throws -> [String] {
    let fd = try descend(path == "." ? [] : Self.components(path))
    guard let dir = fdopendir(fd) else {
      close(fd)
      throw Failure("Cannot list directory.")
    }
    defer { closedir(dir) }
    var entries = [String]()
    var count = 0
    while entries.count < limit, count < 4096, let entry = readdir(dir) {
      count += 1
      let name = withUnsafeBytes(of: entry.pointee.d_name) {
        String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
      }
      guard (try? Self.components(name)) != nil, let info = try? metadata(fd, name) else {
        continue
      }
      if info.st_mode & S_IFMT == S_IFDIR {
        entries.append(name + "/")
      } else if info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 {
        entries.append(name)
      }
    }
    return entries.sorted()
  }

  func search(_ query: String, under path: String) throws -> String {
    guard !query.isEmpty, query.utf8.count <= 256 else {
      throw Failure("Use a short literal query.")
    }
    var queue = [path]
    var remaining = 400
    var budget = 4 * 1024 * 1024
    var hits = [String]()
    while !queue.isEmpty, remaining > 0, budget > 0, hits.count < 50 {
      let dir = queue.removeFirst()
      for entry in try list(dir, limit: remaining) {
        try Task.checkCancellation()
        remaining -= 1
        let child = dir == "." ? entry : dir + "/" + entry
        if entry.hasSuffix("/") {
          if child.split(separator: "/").count < 12 { queue.append(String(child.dropLast())) }
          continue
        }
        guard let text = try? read(child) else { continue }
        budget -= text.utf8.count
        for (i, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
          .enumerated()
        where line.localizedCaseInsensitiveContains(query) {
          hits.append("\(child):\(i+1): " + line.prefix(240))
          if hits.count == 50 { break }
        }
        if budget <= 0 || hits.count == 50 { break }
      }
    }
    return (hits.isEmpty ? "No matches in scanned text." : hits.joined(separator: "\n"))
      + "\nLimited to 400 entries, 4 MiB, 50 hits. Hidden, linked and large files skipped."
  }
}
