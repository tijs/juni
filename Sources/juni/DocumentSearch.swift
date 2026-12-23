import Foundation

enum LineSearch {
  static func tokens(_ text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }

  // The caller can name units or abbreviations in the requested output format.
  static func cues(_ instructions: String) -> Set<String> {
    Set(
      instructions.split { !$0.isLetter }.filter {
        (2...8).contains($0.count) && $0.allSatisfy(\.isUppercase)
      }.map { $0.lowercased() })
  }

  /// Rotate among files after direct matches. Give short, distinct lines the
  /// first chance at spare slots, retaining every source for a shared clause.
  static func interleave(_ passages: [Passage], cues: Set<String>) -> [Passage] {
    var files = [String: Set<String>]()
    for p in passages { files[p.text, default: []].insert(p.source) }
    var ranks = [(Int, Int, Int, Int, Passage)]()
    for chunk in Dictionary(grouping: passages, by: \.source).values {
      let scored = chunk.map { p -> (Int, Int, Int, Passage) in
        let words = tokens(p.text)
        let shared = (files[p.text]?.count ?? 0) >= 3 ? 1 : 0
        let cue = cues.isDisjoint(with: words) ? 1 : 0
        return (shared, cue, words.count, p)
      }.sorted { a, b in
        (a.0, a.1, a.2, a.3.line) < (b.0, b.1, b.2, b.3.line)
      }
      for (i, p) in scored.enumerated() {
        ranks.append((i, p.0, p.1, p.2, p.3))
      }
    }
    ranks.sort { a, b in
      (a.0, a.1, a.2, a.3, a.4.source) < (b.0, b.1, b.2, b.3, b.4.source)
    }
    return ranks.map { $0.4 }
  }
  /// Prioritize one matching unit per file after the headers. Keep the
  /// relative order of all other lines. This never introduces a new source.
  static func coverage(_ input: [Passage], cues: Set<String>) -> [Passage] {
    guard !cues.isEmpty else { return input }
    var covered = Set<String>()
    var headers = [Passage]()
    var pinned = [Passage]()
    var rest = [Passage]()
    for row in input {
      if row.line == 1 {
        headers.append(row)
        if !cues.isDisjoint(with: tokens(row.text)) { covered.insert(row.source) }
      } else if !covered.contains(row.source) && !cues.isDisjoint(with: tokens(row.text)) {
        covered.insert(row.source)
        pinned.append(row)
      } else {
        rest.append(row)
      }
    }
    return headers + pinned + rest
  }

  static func supportingLine(_ line: String, cues: Set<String>) -> Bool {
    if line.contains(".txt") && !DocumentLibrary.references(line).isEmpty { return true }
    return !cues.isEmpty && line.contains(where: \.isNumber) && !cues.isDisjoint(with: tokens(line))
  }

  /// Keep the first and last occurrence of frequent messages ahead of the
  /// middle ones. Only the grouping key ignores digits and short worker tags.
  /// Quoted text, line numbers and explicit numeric matches stay intact.
  static func groupMessages(_ ordered: [Passage], numbers: Set<String>) -> [Passage] {
    var groups = [String: [Int]]()
    for (i, p) in ordered.enumerated() where p.line > 1 {
      if !numbers.isEmpty && !numbers.isDisjoint(with: tokens(p.text)) { continue }
      var line = p.text[...]
      if line.first == "[", let end = line.prefix(21).firstIndex(of: "]"),
        line[..<end].contains(where: \.isNumber)
      {
        line = line[line.index(after: end)...]
      }
      let fields = line.split(whereSeparator: \.isNumber).joined(separator: "#")
      groups[p.source + "\n" + fields, default: []].append(i)
    }
    var later = Set<Int>()
    for indexes in groups.values where indexes.count >= 4 {
      let byLine = indexes.sorted { ordered[$0].line < ordered[$1].line }
      later.formUnion(byLine.dropFirst().dropLast())
    }
    return ordered.indices.filter { !later.contains($0) }.map { ordered[$0] }
      + ordered.indices.filter { later.contains($0) }.map { ordered[$0] }
  }
}
