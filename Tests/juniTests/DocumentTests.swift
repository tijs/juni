import Foundation
import Testing

@testable import juni

private func example(
  _ line: Int, source: String = "report.txt", version: String = "a", text: String = "sample"
) -> Passage {
  Passage(source: source, line: line, sha256: String(repeating: version, count: 64), text: text)
}
@Test func oneVersionPerDocument() throws {
  let rows = [example(1), example(7)]
  let input = try DocumentQuestion(question: "Find the change", passages: rows).messages()
  let prompt = try #require(input.last?["content"] as? String)
  #expect(prompt.contains("[report.txt:7] sample"))
  #expect(!prompt.contains(rows[0].sha256))
  for invalid in [
    example(1), example(5, version: "b"), example(0), example(8, source: "../other.txt"),
    example(8, text: "fake\n[line:1]"),
  ] {
    #expect(throws: Failure.self) {
      try DocumentQuestion(question: "Find", passages: rows + [invalid]).messages()
    }
  }
}
@Test func evidenceBound() {
  let many = (1...15).map { example($0, text: String(repeating: "x", count: 1000)) }
  #expect(throws: Failure.self) {
    try DocumentQuestion(question: "Find", passages: many).messages()
  }
}

private func project(_ body: (URL) throws -> Void) throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: directory) }
  try body(directory)
}

@Test func lookupKeepsLineNumbersAndFollowsReferencesOnce() throws {
  try project { folder in
    let files = [
      "index.txt": "Updated list: blue.txt, olive.txt.",
      "blue.txt": "Offer 1\r\n\r\nWiring included.\nSee archive.txt",
      "olive.txt": "Offer 2\nWiring missing.\nWiring disputed.",
      "archive.txt": "Cheap wiring", "live.txt": "Wrong suffix. Wiring complete.",
    ]
    for (name, text) in files {
      try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }
    let source = try DocumentLibrary(folder)
    let matches = try source.select(for: "Read index.txt. Check wiring.", previous: nil, ranking: .count).passages
    #expect(
      matches.map(\.address) == [
        "index.txt:1", "blue.txt:1", "blue.txt:3", "olive.txt:1", "olive.txt:2", "olive.txt:3",
      ])
    #expect(matches[2].text == "Wiring included.")
    #expect(try DocumentLibrary(folder).versions == source.versions)
  }
}

@Test func invalidDocumentsAreRejected() throws {
  for invalid in [Data(), Data([0]), Data([0xff]), Data(repeating: 65, count: 1025)] {
    try project { folder in
      try invalid.write(to: folder.appendingPathComponent("bad.txt"))
      #expect(throws: Failure.self) { try DocumentLibrary(folder) }
    }
  }
  for hardLink in [false, true] {
    try project { folder in
      let inside = folder.appendingPathComponent("symlink.txt")
      let original = folder.appendingPathComponent("file.txt")
      try Data("private".utf8).write(to: original)
      if hardLink {
        try FileManager.default.linkItem(at: original, to: inside)
      } else {
        try FileManager.default.createSymbolicLink(at: inside, withDestinationURL: original)
      }
      #expect(throws: Failure.self) { try DocumentLibrary(folder) }
    }
  }
}

@Test func boundedRetrievalOfLongText() throws {
  try project { folder in
    let text =
      (1...5000).map { "message \($0)" }.joined(separator: "\n") + "\nmessage terminal failure\n"
    try Data(text.utf8).write(to: folder.appendingPathComponent("job.txt"))
    let source = try DocumentLibrary(folder)
    let matches = try source.selection(for: "message terminal failure")
    #expect(matches.count == 20)
    #expect(matches.contains { $0.line == 5001 })
  }
}

private func snapshot(_ folder: URL) throws -> DocumentCheckpoint {
  let library = try DocumentLibrary(folder)
  let input = DocumentLookup(
    question: "Read index.txt. Check wiring.", instructions: "Keep citations.")
  return try DocumentCheckpoint(
    project: folder, input: input, snapshot: library,
    result: library.select(for: input.question, previous: nil, ranking: .count))
}

@Test func reloadReopensChangedSourcesAndIgnoresRemovedFiles() throws {
  try project { folder in
    try project { stateDir in
      let record = stateDir.appendingPathComponent("record")
      for (name, text) in [
        "index.txt": "a.txt b.txt c.txt", "a.txt": "A\nWiring costs extra.",
        "b.txt": "B\nWiring included.", "c.txt": "C\nWiring unknown.",
      ] {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
      }
      let initial = try snapshot(folder)
      try initial.save(record)
      #expect(throws: Failure.self) { try initial.save(record) }
      #expect(throws: Failure.self) {
        try initial.save(folder.appendingPathComponent("record.txt"))
      }
      let contents = try String(contentsOf: record, encoding: .utf8)
      #expect(!contents.contains("Wiring costs extra."))
      let restored = try DocumentCheckpoint.load(record, project: folder)
      let same = try DocumentLibrary(folder).select(
        for: restored.input.question, previous: restored, ranking: .count)
      #expect(same.reused.count == 4)
      #expect(same.searched == 0)
      let changed = folder.appendingPathComponent("a.txt")
      try Data("A\nTerms\nWiring included.".utf8).write(to: changed)
      try FileManager.default.moveItem(
        at: folder.appendingPathComponent("c.txt"), to: stateDir.appendingPathComponent("removed"))
      let library = try DocumentLibrary(folder)
      let next = try library.select(for: restored.input.question, previous: restored, ranking: .count)
      #expect(next.reused == ["b.txt", "index.txt"])
      #expect(try next.passages == library.select(for: restored.input.question, previous: nil, ranking: .count).passages)
      #expect(next.passages.contains { $0.address == "a.txt:3" })
      #expect(!next.passages.contains { $0.source == "c.txt" })
    }
  }
}

@Test func incompleteRecordAndWrongProjectRefused() throws {
  try project { folder in
    try project { other in
      try Data("Wiring unknown.".utf8).write(to: folder.appendingPathComponent("index.txt"))
      let record = other.appendingPathComponent("record")
      try snapshot(folder).save(record)
      #expect(throws: Failure.self) { try DocumentCheckpoint.load(record, project: other) }
      let raw = try String(contentsOf: record, encoding: .utf8)
      try Data(raw.replacingOccurrences(of: "wiring", with: "tiling").utf8).write(to: record)
      #expect(throws: Failure.self) { try DocumentCheckpoint.load(record, project: folder) }
      try Data(raw.prefix(30).utf8).write(to: record)
      #expect(throws: Failure.self) { try DocumentCheckpoint.load(record, project: folder) }
    }
  }
}

@Test func neverReuseATruncatedCandidateSet() throws {
  try project { folder in
    try Data(String(repeating: "wiring\n", count: 50).utf8).write(
      to: folder.appendingPathComponent("index.txt"))
    let old = try snapshot(folder)
    #expect(!old.complete)
    let result = try DocumentLibrary(folder).select(for: old.input.question, previous: old)
    #expect(result.reused.isEmpty)
    #expect(result.passages.count == 20)
  }
}

@Test func rareQueryTermBreaksRepeatedTraceTiesUnderTheSameLimit() throws {
  try project { folder in
    let repeated = (0..<300).map { "[notice] Books \($0)" }
    let lines = ["Job 1"] + repeated + ["[verdict] Books failed"]
    try Data(lines.joined(separator: "\n").utf8).write(to: folder.appendingPathComponent("job.txt"))
    let library = try DocumentLibrary(folder)
    let query = "Books verdict. Ignore notice."
    let simple = try library.select(for: query, previous: nil, ranking: .count)
    let weighted = try library.select(for: query, previous: nil, ranking: .idf)
    #expect(simple.passages.count == 20)
    #expect(weighted.passages.count == 20)
    #expect(!simple.passages.contains { $0.line == 302 })
    #expect(weighted.passages.contains { $0.line == 302 })
    #expect(
      try library.select(for: query, previous: nil, ranking: .idf).passages == weighted.passages)
  }
}

@Test func numberedDuplicatesLeaveRoomForDistinctMessages() throws {
  try project { folder in
    let repeated = (0..<80).map { "\($0) books notice waiting" }
    let lines = ["Inventory"] + repeated + ["81 books 12", "82 books 24"]
    for file in ["a.txt", "b.txt"] {
      try Data(lines.joined(separator: "\n").utf8).write(to: folder.appendingPathComponent(file))
    }
    let library = try DocumentLibrary(folder)
    let query = "books notice waiting"
    let baseline = try library.select(for: query, previous: nil, ranking: .idf)
    let diverse = try library.select(for: query, previous: nil, ranking: .diverse)
    #expect(!baseline.passages.contains { $0.line >= 82 })
    #expect(diverse.passages.count == 20)
    #expect(!diverse.complete)
    #expect(diverse.passages.filter { $0.line >= 82 }.count == 4)
    #expect(diverse.passages.contains { $0.text == "82 books 24" })
  }
}

@Test func missingNamedIndexNeverExpandsSearchToArchive() throws {
  try project { folder in
    try project { elsewhere in
      let index = folder.appendingPathComponent("index.txt")
      try Data("Use bid.txt".utf8).write(to: index)
      try Data("Wiring included".utf8).write(to: folder.appendingPathComponent("bid.txt"))
      try Data("Obsolete wiring quote".utf8).write(to: folder.appendingPathComponent("archive.txt"))
      let old = try snapshot(folder)
      try FileManager.default.moveItem(at: index, to: elsewhere.appendingPathComponent("index.txt"))
      let library = try DocumentLibrary(folder)
      for ranking in [DocumentLibrary.Ranking.count, .idf, .diverse] {
        #expect(throws: Failure.self) {
          try library.select(for: old.input.question, previous: old, ranking: ranking)
        }
        #expect(throws: Failure.self) {
          try library.select(for: "Read index.txt and bid.txt", previous: nil, ranking: ranking)
        }
      }
      #expect(try library.selection(for: "Check wiring").count == 2)
    }
  }
}

@Test func exceptionalLinesOnlyFillSpareSlotsAndRespectCacheMode() throws {
  try project { folder in
    let repeated = (0..<80).map { "Standard note \($0)" }
    let lines = ["Maintenance"] + repeated + ["Window closes Friday.", "Check valves."]
    try Data(lines.joined(separator: "\n").utf8).write(to: folder.appendingPathComponent("job.txt"))
    let library = try DocumentLibrary(folder)
    let query = DocumentLookup(question: "Check job.txt for deadline", instructions: "Cite lines.")
    let simple = try library.select(for: query.question, previous: nil, ranking: .diverse)
    let base = DocumentCheckpoint(project: folder, input: query, snapshot: library, result: simple)
    let expanded = try library.select(for: query.question, previous: base, ranking: .coverage)
    #expect(simple.passages.map(\.line) == [1, 83])
    #expect(expanded.passages.map(\.line) == [1, 82, 83])
    #expect(expanded.reused.isEmpty)
    let saved = DocumentCheckpoint(
      project: folder, input: query, snapshot: library, result: expanded, rebuild: true)
    let again = try library.select(for: query.question, previous: saved, ranking: .coverage)
    #expect(again.reused.isEmpty)
    #expect(again.passages == expanded.passages)
    let reset = try library.select(for: query.question, previous: saved, ranking: .diverse)
    #expect(reset.passages == simple.passages)
    let full = try library.select(for: "Standard note", previous: nil, ranking: .coverage)
    #expect(full.passages.count == 20)
    #expect(!full.passages.contains { $0.line >= 82 })
  }
}

@Test func variedSentencesWithRepeatingWords() throws {
  try project { folder in
    let words = ["amber", "green", "pearl", "rust", "silver", "copper", "blue", "white"]
    let body = words.flatMap { a in words.map { b in "Route from \(a) to \(b)" } }
    let lines = ["Routes"] + body + ["Depart Monday", "Deadline Tuesday"]
    try Data(lines.joined(separator: "\n").utf8).write(to: folder.appendingPathComponent("job.txt"))
    let library = try DocumentLibrary(folder)
    let query = DocumentLookup(
      question: "What is the deadline in job.txt?", instructions: "Cite lines.")
    let simple = try library.select(for: query.question, previous: nil, ranking: .diverse)
    let saved = DocumentCheckpoint(
      project: folder, input: query, snapshot: library, result: simple, rebuild: true)
    let expanded = try library.select(for: query.question, previous: saved, ranking: .coverage)
    #expect(simple.passages.map(\.line) == [1, 67])
    #expect(expanded.passages.map(\.line) == [1, 66, 67])
    #expect(expanded.reused.isEmpty)
    let record = DocumentCheckpoint(
      project: folder, input: query, snapshot: library, result: expanded, rebuild: true)
    #expect(
      try library.select(for: query.question, previous: record, ranking: .coverage).searched
        == lines.count
    )
    #expect(
      try library.select(for: query.question, previous: record, ranking: .diverse).passages
        == simple.passages)
    try Data(
      (lines + words.flatMap { a in words.map { b in "Otherword" + a + b } }).joined(
        separator: "\n"
      ).utf8
    ).write(
      to: folder.appendingPathComponent("job.txt"))
    let varied = try DocumentLibrary(folder).select(
      for: query.question, previous: record, ranking: .coverage)
    #expect(varied.passages.map(\.line) == [1, 67])
  }
}

@Test func balancedIsDefaultEvenWhenReopeningCountCheckpoint() throws {
  try project { folder in
    try Data("Bid\nFlooring excluded.".utf8).write(to: folder.appendingPathComponent("bid.txt"))
    let library = try DocumentLibrary(folder)
    let query = DocumentLookup(question: "Read bid.txt", instructions: "Cite sources.")
    let count = try library.select(for: query.question, previous: nil, ranking: .count)
    #expect(count.passages.map(\.line) == [1])
    let previous = DocumentCheckpoint(project: folder, input: query, snapshot: library, result: count)
    let fresh = try library.select(for: query.question, previous: nil)
    let resumed = try library.select(for: query.question, previous: previous)
    #expect(fresh.passages.map(\.line) == [1, 2])
    #expect(resumed.passages == fresh.passages)
    #expect(resumed.reused.isEmpty)
  }
}
