import Foundation
import Testing

@testable import ClawCore

@Suite
struct WorkspaceValuesTests {
  @Test(arguments: [
    ("memory/2026-10-08.md", true),
    ("reports/2026-10-08.md", false),
    ("memory/nested/2026-10-08.md", false),
    ("memory/2026-02-30.md", false),
    ("memory/2026-10-08.txt", false),
  ])
  func datedJournalUsesSharedPrivateClassification(path: String, expected: Bool) {
    // given / when / then
    #expect(
      WorkspaceFile.isPrivateData(
        canonicalPath: "/workspace/" + path,
        canonicalRoot: "/workspace"
      ) == expected
    )
  }
}
