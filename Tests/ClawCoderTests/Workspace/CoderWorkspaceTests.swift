import ClawCore
import Foundation
import Testing

@testable import ClawCoder

@Suite
struct CoderWorkspaceTests {
  @Test
  func separateRef() async throws {
    // given
    let fixture = try await GitWorkspaceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    let commitA = try await fixture.git(["rev-parse", "HEAD"])
    try await fixture.git(["update-ref", "refs/remotes/archive/only-a", commitA])
    try await fixture.git(["checkout", "--orphan", "second"])
    try fixture.write("file.txt", "commit B\n")
    try await fixture.commit()
    try await fixture.git(["branch", "-D", "trunk"])
    try fixture.write("file.txt", "staged B\n")
    try await fixture.git(["add", "."])
    try fixture.write("file.txt", "dirty B\n")
    let indexBefore = try Data(contentsOf: fixture.source.appendingPathComponent(".git/index"))
    let sentinel = fixture.root.appendingPathComponent("hook-ran")
    let hook = fixture.source.appendingPathComponent(".git/hooks/post-checkout")
    try Data("#!/bin/sh\ntouch '\(sentinel.path)'\n".utf8).write(to: hook)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    try await fixture.git(["config", "core.fsmonitor", hook.path])
    try await fixture.git(["config", "fixture.secret", "must-not-copy"])
    let prepared = try await CoderRequestPreparer(executionPolicyID: "test").prepare(
      fixture.request(mode: .separate, ref: "refs/remotes/archive/only-a")
    )

    let processes = ProcessFixture()

    // when
    let state = try await CoderWorkspace().prepare(
      fixture.invocation(prepared),
      recordProcess: processes.record
    )
    let destination = URL(fileURLWithPath: state.directory)

    // then
    #expect(processes.receipt?.phase == .prepare)
    #expect(state.startingCommit == commitA)
    #expect(
      try String(contentsOf: destination.appendingPathComponent("file.txt"), encoding: .utf8)
        == "original\n"
    )
    #expect(
      try Data(contentsOf: fixture.source.appendingPathComponent(".git/index")) == indexBefore
    )
    #expect(
      try String(contentsOf: fixture.source.appendingPathComponent("file.txt"), encoding: .utf8)
        == "dirty B\n"
    )
    #expect(!FileManager.default.fileExists(atPath: sentinel.path))
    #expect(
      !FileManager.default.fileExists(
        atPath: destination.appendingPathComponent(".git/objects/info/alternates").path
      )
    )
    #expect(
      !FileManager.default.fileExists(
        atPath: destination.appendingPathComponent(".git/hooks/post-checkout").path
      )
    )
    #expect(try await fixture.git(["remote"], at: destination).isEmpty)
    let config = try String(
      contentsOf: destination.appendingPathComponent(".git/config"),
      encoding: .utf8
    )
    #expect(!config.contains("must-not-copy"))
    let sourceInodes = try objectInodes(in: fixture.source)
    let copyInodes = try objectInodes(in: destination)
    #expect(!sourceInodes.isEmpty && !copyInodes.isEmpty)
    #expect(sourceInodes.isDisjoint(with: copyInodes))
  }

  @Test
  func frozenPublication() async throws {
    // given
    let fixture = try await GitWorkspaceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try await fixture.git(["remote", "add", "origin", "git@github.com:Owner/Repo.git"])
    let prepared = try await CoderRequestPreparer(executionPolicyID: "test").prepare(
      fixture.request(mode: .separate, deliverable: .pullRequest)
    )
    let state = try await CoderWorkspace().prepare(fixture.invocation(prepared)) { _ in }
    let destination = URL(fileURLWithPath: state.directory)
    #expect(
      try await fixture.git(["remote", "get-url", "origin"], at: destination)
        == "https://github.com/owner/repo.git"
    )
    #expect(prepared.publicationRepository == "owner/repo")

    // when
    try await fixture.git(["remote", "set-url", "origin", "https://github.com/other/destination"])

    // then
    await #expect(throws: CoderError.staleApproval) {
      try await CoderWorkspace().prepare(fixture.invocation(prepared)) { _ in }
    }
  }

  @Test
  func effectivePublicationOrigin() async throws {
    // given
    let fixture = try await GitWorkspaceFixture()
    defer { try? FileManager.default.removeItem(at: fixture.root) }
    try await fixture.git(["remote", "add", "origin", "github:repo"])
    try await fixture.git(["config", "url.https://github.com/other/.insteadOf", "github:"])
    try await fixture.git(["config", "remote.origin.pushurl", "git@github.com:other/repo.git"])
    let preparer = CoderRequestPreparer(executionPolicyID: "test")

    // when
    let prepared = try await preparer.prepare(fixture.request(deliverable: .pullRequest))
    try await fixture.git(["config", "remote.origin.pushurl", "https://github.com/third/repo"])

    // then
    #expect(prepared.publicationRepository == "other/repo")
    await #expect(throws: CoderError.self) {
      try await preparer.prepare(fixture.request(deliverable: .pullRequest))
    }
  }
}

// MARK: - Object independence

private extension CoderWorkspaceTests {
  func objectInodes(in directory: URL) throws -> Set<UInt64> {
    let objects = directory.appendingPathComponent(".git/objects")
    let enumerator = try #require(
      FileManager.default.enumerator(at: objects, includingPropertiesForKeys: nil)
    )
    var inodes = Set<UInt64>()
    for case let url as URL in enumerator {
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      let isRegular = attributes[.type] as? FileAttributeType == .typeRegular
      if isRegular, let inode = attributes[.systemFileNumber] as? NSNumber {
        inodes.insert(inode.uint64Value)
      }
    }
    return inodes
  }
}
