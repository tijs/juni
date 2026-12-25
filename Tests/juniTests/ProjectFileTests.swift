import Foundation
import Testing

@testable import juni

func scratchFolder() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  return root
}

@Test func scopedFilesRejectLinksAndStaleContent() throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let files = try ProjectFiles(root)
  for bad in [
    "", "..", "../x", "/tmp/x", ".git/config", "a/b/../c", "x//y", "a/.ssh", "a\u{0000}b", "abc\n",
    "x\\y", ".\u{301}hidden", "a/.\u{301}hidden",
  ] {
    #expect(throws: Failure.self) { try files.save(Data(), path: bad) }
  }
  #expect(try ProjectFiles.components("sub/\u{301}name") == ["sub", "\u{301}name"])
  let data = Data("red\nblue\n".utf8)
  _ = try files.save(data, path: "sample")
  #expect(try files.list(".") == ["sample"])
  #expect(try files.search("BLUE", under: ".").contains("sample:2: blue"))
  #expect(throws: Failure.self) { try files.save(Data(), path: "sample") }
  #expect(throws: Failure.self) { try files.save(Data(), path: "sample", replacing: "stale") }
  _ = try files.save(Data("new".utf8), path: "sample", replacing: digest(data))
  #expect(try files.read("sample") == "new")
  try FileManager.default.createSymbolicLink(
    at: root.appendingPathComponent("alias"), withDestinationURL: root)
  #expect(throws: Failure.self) { try files.read("alias/sample") }
  #expect(throws: Failure.self) { try files.save(data, path: "alias/target") }
  try FileManager.default.linkItem(
    at: root.appendingPathComponent("sample"), to: root.appendingPathComponent("hard"))
  #expect(throws: Failure.self) { try files.read("hard") }
  #expect(try files.list(".").isEmpty)
}

@Test func exactEditPreservesBytesAndRejectsAmbiguousChanges() throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let files = try ProjectFiles(root)
  let original = Data("e\u{301} / aaa\r\nTuesday\r\n".utf8)
  _ = try files.save(original, path: "days")
  for old in ["aa", "é", "missing", ""] {
    #expect(throws: Failure.self) {
      try files.edit("days", old: old, replacement: "x", expected: digest(original))
    }
  }
  _ = try files.edit("days", old: "Tuesday", replacement: "Thursday", expected: digest(original))
  #expect(
    try Data(contentsOf: root.appendingPathComponent("days"))
      == Data("e\u{301} / aaa\r\nThursday\r\n".utf8))
  #expect(throws: Failure.self) {
    try files.edit("days", old: "Thursday", replacement: "Friday", expected: digest(original))
  }
}
