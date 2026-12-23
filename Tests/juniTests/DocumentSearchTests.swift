import Foundation
import Testing

@testable import juni

@Test func sharedBoilerplateDoesNotSuppressDirectMatches() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  for name in ["amber", "moss", "lake"] {
    let repeated = (0..<40).map { "Standard condition \($0)" }
    let body =
      ["Header"] + repeated + ["Clocks included", "Deposit applies", "Special for \(name)"]
    try Data(body.joined(separator: "\n").utf8).write(
      to: root.appendingPathComponent(name + ".txt"))
  }
  let source = try DocumentLibrary(root)
  let selection = try source.select(for: "Clocks", previous: nil, ranking: .coverage)
  #expect(selection.passages.filter { $0.text == "Clocks included" }.count == 3)
  #expect(selection.passages.filter { $0.text.hasPrefix("Special") }.count == 3)
  #expect(selection.reused.isEmpty)
  #expect(selection.passages.count == 12)
}

@Test func rotateFilesAndKeepSharedClauses() {
  let cues = LineSearch.cues("Return a JSON object with amounts in EUR.")
  #expect(cues == ["json", "eur"])
  var rows = [Passage]()
  for name in ["a.txt", "b.txt", "c.txt"] {
    for (index, text) in ["Shared clause", "Short \(name)", "Estimate EUR \(name)"].enumerated() {
      rows.append(
        Passage(
          source: name, line: index + 2, sha256: String(repeating: "0", count: 64), text: text))
    }
  }
  let ranked = LineSearch.interleave(rows, cues: cues)
  #expect(ranked.prefix(3).map(\.line) == [4, 4, 4])
  #expect(LineSearch.interleave(rows, cues: []).prefix(3).map(\.line) == [3, 3, 3])
  #expect(Set(ranked.prefix(3).map(\.source)).count == 3)
  #expect(ranked.suffix(3).allSatisfy { $0.text == "Shared clause" })
  #expect(LineSearch.interleave(rows.reversed(), cues: cues) == ranked)
}

@Test func coverageProtectsOneUnitPerFileUnderContention() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  for name in ["alpha", "beta", "gamma"] {
    let repeated = (0..<80).map { "Monitoring frame \($0)" }
    let body = ["Report"] + repeated + ["Velocity 27 MPH", "Extra 35 MPH"]
    try Data(body.joined(separator: "\n").utf8).write(
      to: root.appendingPathComponent(name + ".txt"))
  }
  let source = try DocumentLibrary(root)
  let cues = LineSearch.cues("Answer in MPH")
  let simple = try source.select(for: "Monitoring", previous: nil, ranking: .diverse, extra: cues)
  let covered = try source.select(for: "Monitoring", previous: nil, ranking: .coverage, extra: cues)
  #expect(simple.passages.count == 20 && covered.passages.count == 20)
  #expect(!simple.passages.contains { $0.line >= 82 })
  #expect(covered.passages.filter { $0.line == 82 }.count == 3)
  #expect(!covered.passages.contains { $0.line == 83 })
  #expect(Set(covered.passages.map(\.address)).count == 20)
}

@Test func wholeScopeWhenItFitsOrUseTheSameFallback() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  try Data("Read active.txt".utf8).write(to: root.appendingPathComponent("index.txt"))
  try Data("Obsolete equipment".utf8).write(to: root.appendingPathComponent("archive.txt"))
  let file = root.appendingPathComponent("active.txt")
  let question = "Use index.txt to check equipment"
  for (size, width, fits) in [(19, 10, true), (20, 10, false), (19, 850, false)] {
    let line = String(repeating: "x", count: width)
    try Data(String(repeating: line + "\n", count: size).utf8).write(to: file)
    let library = try DocumentLibrary(root)
    let result = try library.select(for: question, previous: nil, ranking: .fit)
    #expect(!result.passages.contains { $0.source == "archive.txt" })
    if fits {
      #expect(result.passages.count == 20)
    } else {
      #expect(
        try result.passages
          == library.select(for: question, previous: nil, ranking: .coverage).passages)
    }
  }
}

@Test func balancedKeepsAnErrorAmongNumberedJobs() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  var lines = ["Daily build"]
  for i in 1...100 { lines.append("[worker-\(i)] build exit status pending job \(9000+i)") }
  lines[49] = "main.c:4:2: error: unknown type 'blade'"
  lines[50] = "EXIT build status 2"
  try Data(lines.joined(separator: "\n").utf8).write(to: root.appendingPathComponent("output.txt"))
  let library = try DocumentLibrary(root)
  let result = try library.select(
    for: "Build error and exit status for job 9067", previous: nil, ranking: .balanced)
  #expect(result.passages.count == 20)
  #expect(Set([1, 2, 50, 51, 68, 101]).isSubset(of: result.passages.map(\.line)))
  for p in result.passages { #expect(lines[p.line - 1] == p.text) }
  #expect(!result.complete)
}

@Test func balancedKeepsTermsWhenAnIndexGrows() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  for (name, body) in [
    "index.txt": "Harbour\nSee fees.txt\n" + String(repeating: "Office closed\n", count: 21),
    "fees.txt": "Current\nEUR 120\nNo additional charge.\n",
    "old.txt": "Harbour EUR 90",
  ] {
    try Data(body.utf8).write(to: root.appendingPathComponent(name))
  }
  let library = try DocumentLibrary(root)
  let result = try library.select(
    for: "Use index.txt", previous: nil, ranking: .balanced, extra: ["eur"])
  #expect(
    result.passages.map(\.address) == [
      "index.txt:1", "index.txt:2", "fees.txt:1", "fees.txt:2", "fees.txt:3",
    ])
  #expect(DocumentLibrary.Ranking.balanced.rebuilds)
  #expect(LineSearch.supportingLine("Full fee EUR 120", cues: ["eur"]))
  #expect(!LineSearch.supportingLine("EUR conversion", cues: ["eur"]))
  #expect(LineSearch.supportingLine("See missing.txt.", cues: []))
}

@Test func balancedKeepsNamedHeaderAheadOfLinkedHeaders() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? FileManager.default.removeItem(at: root) }
  let links = (1...20).map { "part\($0).txt" }
  for name in links {
    try Data("Department report".utf8).write(to: root.appendingPathComponent(name))
  }
  let index = "Assigned office is Riga.\n" + links.joined(separator: " ")
  try Data(index.utf8).write(to: root.appendingPathComponent("zindex.txt"))
  let library = try DocumentLibrary(root)
  let result = try library.select(
    for: "Which office is assigned in zindex.txt?", previous: nil, ranking: .balanced)
  #expect(result.passages.first?.address == "zindex.txt:1")
  #expect(result.passages.count == 20)
  #expect(!result.complete)
}
