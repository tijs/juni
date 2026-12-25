import Darwin
import Foundation

/// A snapshot of a flat folder chosen by the caller. Files are opened relative to
/// the directory descriptor. Neither a link nor a special file is a document.
struct DocumentLibrary {
  enum Ranking: String {
    case count, idf, diverse, coverage, fit, balanced
    static let defaultRanking: Ranking = .balanced
    var rebuilds: Bool { self == .coverage || self == .fit || self == .balanced }
  }
  struct Source {
    let name: String
    let hash: String
    let lines: [String]
    func passage(_ number: Int) -> Passage {
      Passage(source: name, line: number, sha256: hash, text: lines[number - 1])
    }
  }

  let sources: [Source]

  // Interactive projects can contain other files. The caller collects only
  // scoped text through ProjectFiles and never opens a model-supplied URL.
  init(project: ProjectFiles, path: String) throws {
    let names = try project.list(path, limit: 401)
    guard names.count <= 400 else { throw Failure("Choose a smaller folder for document search.") }
    let documents = names.filter(Passage.validName)
    guard (1...64).contains(documents.count) else {
      throw Failure("Choose a folder with 1–64 lowercase .txt documents.")
    }
    var budget = 4 * 1024 * 1024
    var items = [Source]()
    for name in documents {
      try Task.checkCancellation()
      let text = try project.read(path == "." ? name : path + "/" + name)
      budget -= text.utf8.count
      guard budget >= 0 else { throw Failure("Choose fewer documents (4 MiB total).") }
      let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(
        String.init)
      guard lines.count <= 40000, lines.allSatisfy({ $0.utf8.count <= 1024 }) else {
        throw Failure("Document lines exceed bounds in " + name)
      }
      items.append(Source(name: name, hash: digest(Data(text.utf8)), lines: lines))
    }
    sources = items
  }

  init(_ directory: URL) throws {
    let path = directory.standardizedFileURL.path
    let root = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard root >= 0 else { throw Failure("Expected a readable document directory") }
    defer { close(root) }
    var files = [Source]()
    var remaining = 4 * 1024 * 1024
    let names = try FileManager.default.contentsOfDirectory(atPath: path).sorted()
    guard (1...64).contains(names.count) else { throw Failure("Expected 1 to 64 text files") }
    for name in names {
      guard Passage.validName(name) else { throw Failure("Expected a flat text project") }
      let fd = openat(root, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
      guard fd >= 0 else { throw Failure("Cannot open document") }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
      defer { close(fd) }
      var info = stat()
      guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
        info.st_size > 0, info.st_size <= min(remaining, 1024 * 1024)
      else { throw Failure("Expected a bounded regular document") }
      let bytes = try file.read(upToCount: Int(info.st_size) + 1) ?? Data()
      guard bytes.count == info.st_size, !bytes.contains(0),
        let text = String(data: bytes, encoding: .utf8)
      else { throw Failure("Incomplete or invalid UTF-8 document") }
      remaining -= bytes.count
      let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(
        String.init)
      guard lines.count <= 40000, lines.allSatisfy({ $0.utf8.count <= 1024 }) else {
        throw Failure("Document lines exceed bounds")
      }
      files.append(Source(name: name, hash: digest(bytes), lines: lines))
    }
    sources = files
  }

  var versions: [String: String] {
    Dictionary(uniqueKeysWithValues: sources.map { ($0.name, $0.hash) })
  }

  // A name in the question is a starting point. Follow filenames in that
  // document one level. Without a starting point, search the whole folder.
  func selection(for question: String) throws -> [Passage] {
    try select(for: question, previous: nil).passages
  }

  func scope(for question: String) throws -> (Set<String>, [Source]) {
    guard !question.isEmpty, question.utf8.count <= 2000 else {
      throw Failure("Expected a short lookup question")
    }
    let named = Self.references(question)
    let missing = named.subtracting(versions.keys)
    guard missing.isEmpty else {
      throw Failure("Missing requested document: " + missing.sorted().joined(separator: ", "))
    }
    let links = sources.filter { named.contains($0.name) }.map { $0.lines.joined(separator: "\n") }
      .joined(separator: "\n")
    let referenced = Self.references(links)
    let eligible = sources.filter {
      named.isEmpty || named.contains($0.name) || referenced.contains($0.name)
    }
    return (named, eligible)
  }

  func select(
    for question: String, previous: DocumentCheckpoint?, ranking: Ranking = .defaultRanking,
    extra: Set<String> = []
  ) throws
    -> Selection
  {
    let (named, eligible) = try scope(for: question)
    let balanced = ranking == .balanced
    let fit = ranking == .fit || balanced
    if fit {
      // Avoid dropping context when the whole scope fits. Stop collecting
      // at 21 nonempty lines so a huge project never creates a second copy.
      var rows = [Passage]()
      collect: for source in eligible {
        for (index, line) in source.lines.enumerated() where !line.isEmpty {
          rows.append(source.passage(index + 1))
          if rows.count > 20 { break collect }
        }
      }
      let full = Self.bounded(
        rows, named: named, reused: [], searched: eligible.reduce(0) { $0 + $1.lines.count })
      if full.complete { return full }
    }
    let ranking: Ranking = fit ? .coverage : ranking
    let query = Self.terms(question)
    let numbers =
      balanced ? Set(LineSearch.tokens(question).filter { $0.allSatisfy(\.isNumber) }) : []
    var candidates = [(terms: Set<String>, passage: Passage)]()
    var supplements = [Passage]()
    var frequency = [String: Int]()
    var reused = [String]()
    var searched = 0
    for source in eligible {
      let offsets: [Int]
      let rare: Set<Int>
      if !ranking.rebuilds, let previous, previous.complete, previous.rebuild != true,
        previous.supplemented != true, previous.distinctive != true,
        previous.input.question == question,
        previous.sources[source.name] == source.hash, let numbers = previous.references[source.name]
      {
        guard !numbers.isEmpty, Set(numbers).count == numbers.count,
          numbers.allSatisfy({ $0 > 0 && $0 <= source.lines.count })
        else { throw Failure("Invalid saved line reference") }
        offsets = numbers.map { $0 - 1 }
        rare = []
        reused.append(source.name)
      } else {
        offsets = Array(source.lines.indices)
        searched += offsets.count
        rare = ranking == .coverage ? Self.distinctiveLines(source.lines) : []
      }
      let attachment =
        balanced && !named.isEmpty && !named.contains(source.name)
        && source.lines.count - (source.lines.last == "" ? 1 : 0) <= 20
      for offset in offsets {
        let line = source.lines[offset]
        if line.isEmpty { continue }
        var overlap = query.intersection(Self.terms(line))
        if !numbers.isEmpty { overlap.formUnion(numbers.intersection(LineSearch.tokens(line))) }
        if offset == 0 || !overlap.isEmpty {
          candidates.append((overlap, source.passage(offset + 1)))
          if ranking != .count {
            for term in overlap { frequency[term, default: 0] += 1 }
          }
        } else if rare.contains(offset) || attachment
          || (balanced && LineSearch.supportingLine(line, cues: extra))
        {
          supplements.append(source.passage(offset + 1))
        }
      }
    }
    // Count each query term once per line. Complete cached searches contain all
    // lines with nonzero overlap, so reuse cannot change the denominator.
    let total = Double(eligible.reduce(0) { $0 + $1.lines.count })
    let weights = frequency.mapValues { log((total + 1) / Double(1 + $0)) + 1 }
    var ranked = candidates.map { hit -> (score: Double, passage: Passage) in
      if hit.passage.line == 1 { return (.infinity, hit.passage) }
      if ranking == .count { return (Double(hit.terms.count), hit.passage) }
      let score = hit.terms.sorted().reduce(0.0) { $0 + (weights[$1] ?? 0) }
      return (score, hit.passage)
    }
    ranked.sort { left, right in
      if left.score != right.score { return left.score > right.score }
      // Reserve space for explicitly requested headers before linked files
      // can fill the line or byte budget.
      if balanced && left.passage.line == 1 && right.passage.line == 1 {
        let a = named.contains(left.passage.source)
        let b = named.contains(right.passage.source)
        if a != b { return a }
      }
      return left.passage.address < right.passage.address
    }
    if ranking == .diverse || ranking == .coverage {
      // Ignore only a leading sequence number when grouping repeated messages.
      // Keep later values, filenames and original source addresses intact.
      var seen = Set<String>()
      var deferred = [Passage]()
      var preferred = [Passage]()
      for hit in ranked {
        let passage = hit.passage
        let columns = passage.text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        let body =
          columns.count == 2 && columns[0].allSatisfy(\.isNumber)
          ? String(columns[1]) : passage.text
        if passage.line == 1 || seen.insert(passage.source + "\n" + body).inserted {
          preferred.append(passage)
        } else {
          deferred.append(passage)
        }
      }
      if ranking == .coverage { supplements = LineSearch.interleave(supplements, cues: extra) }
      let combined = preferred + deferred + supplements
      let ordered = ranking == .coverage ? LineSearch.coverage(combined, cues: extra) : combined
      let prioritized = balanced ? LineSearch.groupMessages(ordered, numbers: numbers) : ordered
      return Self.bounded(prioritized, named: named, reused: reused, searched: searched)
    }
    return Self.bounded(ranked.map(\.passage), named: named, reused: reused, searched: searched)
  }

  // Only consider spare lines in files with a limited number of unusual words.
  private static func distinctiveLines(
    _ lines: [String]
  )
    -> Set<Int>
  {
    guard lines.count >= 32 else { return [] }
    var occurrences = [String: Int]()
    var count = 0
    for i in lines.indices.dropFirst() {
      let words = Set(lines[i].lowercased().split { !$0.isLetter }.filter { $0.count >= 3 })
      guard !words.isEmpty else { continue }
      for word in words {
        let term = String(word)
        occurrences[term] = occurrences[term] == nil ? i : -1
      }
      count += 1
    }
    guard count >= 32 else { return [] }
    let offsets = Set(occurrences.values.filter { $0 >= 0 })
    return offsets.count <= 32 ? offsets : []
  }

  private static func bounded(
    _ ranked: [Passage], named: Set<String>, reused: [String], searched: Int
  ) -> Selection {
    var selected = [Passage]()
    var remaining = 12000
    for hit in ranked {
      let cost = hit.address.utf8.count + hit.text.utf8.count + 4
      if cost <= remaining {
        selected.append(hit)
        remaining -= cost
        if selected.count == 20 { break }
      }
    }
    selected.sort {
      let a = named.contains($0.source)
      let b = named.contains($1.source)
      if a != b { return a }
      return ($0.source, $0.line) < ($1.source, $1.line)
    }
    return Selection(
      passages: selected, complete: ranked.count == selected.count, reused: reused,
      searched: searched)
  }

  static func references(_ text: String) -> Set<String> {
    let parts = text.split { !$0.isLetter && !$0.isNumber && !"-_.".contains($0) }
    return Set(
      parts.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter {
        $0.hasSuffix(".txt")
      })
  }

  private static func terms(_ text: String) -> Set<String> {
    Set(
      text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 4 }.map(
        String.init))
  }
}

struct DocumentLookup: Codable {
  let question: String
  let instructions: String
}
