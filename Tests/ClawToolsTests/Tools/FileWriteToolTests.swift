import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawTools

@Suite
struct FileWriteToolTests {
  @Test
  func createApprovedWriteFailsClosedWhenTheTargetAppearsAfterApproval() async throws {
    // given
    let root = try makeTemporaryRoot(prefix: "file-write")
    defer { try? FileManager.default.removeItem(at: root) }
    let tool = FileWriteTool(workspaceRoot: root, redactor: SecretRedactor(secretValues: []))
    let arguments = JSONValue.object(["path": .string("plan.md"), "content": .string("late")])
    guard case .resolved(let target) = tool.canonicalTarget(arguments: arguments) else {
      Issue.record("Expected an approved create target")
      return
    }

    // when
    try Data("raced in".utf8).write(to: URL(fileURLWithPath: target))
    let payload = await tool.execute(arguments: arguments, canonicalTarget: target)

    // then
    #expect(payload.status == .error)
    #expect(try String(contentsOfFile: target, encoding: .utf8) == "raced in")
  }

  @Test(arguments: [true, false])
  func executeFailsClosedWhenAPathComponentIsRetargetedAfterApproval(
    insideWorkspace: Bool
  ) async throws {
    // given
    let base = try makeTemporaryRoot(prefix: "file-write")
    let manager = FileManager.default
    defer { try? manager.removeItem(at: base) }
    let root = base.appendingPathComponent("workspace")
    let folder = root.appendingPathComponent("sub")
    let other = (insideWorkspace ? root : base).appendingPathComponent("other")
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)
    try manager.createDirectory(at: other, withIntermediateDirectories: true)
    let tool = FileWriteTool(workspaceRoot: root, redactor: SecretRedactor(secretValues: []))
    let arguments = JSONValue.object(["path": .string("sub/new.txt"), "content": .string("drift")])
    guard case .resolved(let target) = tool.canonicalTarget(arguments: arguments) else {
      Issue.record("Expected an approved create target")
      return
    }

    // when the symlink stays inside the workspace, only exact target binding can stop the write
    try manager.removeItem(at: folder)
    try manager.createSymbolicLink(at: folder, withDestinationURL: other)
    let payload = await tool.execute(arguments: arguments, canonicalTarget: target)

    // then
    #expect(payload.status == .error)
    #expect(!manager.fileExists(atPath: other.appendingPathComponent("new.txt").path))
  }
}
