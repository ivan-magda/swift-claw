import Foundation
import Testing

@testable import ClawWorkspace

@Suite
struct WorkspaceEnsureRootTests {
  @Test
  func ensureRootExistsCreatesAnOwnerOnlyDirectory() throws {
    // given
    let parent = try makeTemporaryRoot()
    defer { try? FileManager.default.removeItem(at: parent) }
    let root = parent.appendingPathComponent("workspace", isDirectory: true)

    // when
    try FileSystemWorkspace(root: root).ensureRootExists()

    // then — owner-only (0700), matching the state root the sandbox lives under
    let permissions =
      try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int
    #expect(permissions == 0o700)
  }
}
