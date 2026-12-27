import Foundation
import Testing

@testable import juni

@Test func verifyMeiReadinessBeforeUse() throws {
  let scheduler = MeiHost.Service.Scheduler(activeGenerations: 0, queueDepth: 0, admitted: 0)
  try MeiHost.Service(model: "glimmer-1.5-iq3", contextCap: 8192, scheduler: scheduler).validate()
  #expect(throws: Failure.self) {
    try MeiHost.Service(model: "other", contextCap: 8192, scheduler: scheduler).validate()
  }
  #expect(throws: Failure.self) {
    try MeiHost.Service(model: "glimmer-1.5-iq3", contextCap: 4096, scheduler: scheduler).validate()
  }
}

@MainActor @Test func modelLockExcludesAnotherOwnerAndRejectsLinks() throws {
  let root = try scratchFolder()
  defer { try? FileManager.default.removeItem(at: root) }
  let target = root.appendingPathComponent("owner")
  let first = try MeiHost.lock(target)
  #expect(throws: Failure.self) { try MeiHost.lock(target) }
  try first.close()
  try MeiHost.lock(target).close()
  let alias = root.appendingPathComponent("alias")
  try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
  #expect(throws: Failure.self) { try MeiHost.lock(alias) }
}

@Test func glimmerInheritsMeiPrefixReusePolicy() {
  let arguments = MeiHost.launchArguments
  #expect(arguments.contains("muse-glimmer-1.5-mlx"))
  #expect(!arguments.contains("--cache-mode"))
  #expect(!arguments.contains("--cache-reuse"))
}
