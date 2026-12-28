import ClawTestSupport
import Foundation
import Testing

@testable import ClawCore

/// The mode the resolver is expected to leave on a directory it creates. Read back through
/// `FileManager` rather than restated as a literal at each call site.
private func posixPermissions(of url: URL) throws -> Int? {
  let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
  return (attributes[.posixPermissions] as? NSNumber)?.intValue
}

@Suite
struct StateRootResolverTests {
  // MARK: - Creation

  @Test
  func anExplicitPathIsCreatedAtTheOwnerOnlyMode() throws {
    // given
    let parent = try makeTemporaryRoot(prefix: "state-root-explicit")
    defer { try? FileManager.default.removeItem(at: parent) }
    let named = parent.appendingPathComponent("root", isDirectory: true)

    // when
    let resolved = try StateRootResolver.createStateRoot(for: named.path)

    // then
    #expect(resolved.standardizedFileURL == named.standardizedFileURL)
    #expect(try posixPermissions(of: resolved) == 0o700)
  }
}
