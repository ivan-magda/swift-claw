import ClawCore
import Foundation
import Testing

@testable import ClawWorkspace

@Suite
struct WorkspaceSkillsScannerTests {
  private static let validManifest = """
    ---
    name: summarize
    description: Summarize owner-provided text.
    ---
    # Summarize

    Body content the index ignores.
    """

  @Test
  func manifestWrittenWithCRLFLineEndingsIsIndexed() throws {
    // given - an editor that writes CRLF; the fences and the YAML are otherwise identical
    let root = try makeTemporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let manifest = Self.validManifest.replacingOccurrences(of: "\n", with: "\r\n")
    try writeSkill(named: "summarize", manifest: manifest, under: root)
    let workspace = FileSystemWorkspace(root: root)

    // when
    let result = workspace.scanSkills()

    // then
    #expect(result.warnings.isEmpty)
    let descriptor = try #require(result.descriptors.first)
    #expect(descriptor.name == "summarize")
    #expect(descriptor.description == "Summarize owner-provided text.")
  }

  @Test
  func collidingNamesDropEveryClaimantAndWarn() {
    // given - unreachable through one scan root once name == directory holds; guarded anyway.
    let skillsRoot = URL(fileURLWithPath: "/tmp/skills", isDirectory: true)
    let directory = { (name: String) in
      skillsRoot.appendingPathComponent(name, isDirectory: true)
    }
    let descriptors = [
      SkillDescriptor(name: "alpha", description: "One.", directory: directory("one")),
      SkillDescriptor(name: "beta", description: "Kept.", directory: directory("beta")),
      SkillDescriptor(name: "alpha", description: "Two.", directory: directory("two")),
    ]

    // when
    let reconciled = FileSystemWorkspace.withoutCollidingNames(descriptors)

    // then - silent shadowing is the bug class, so no claimant wins.
    #expect(reconciled.descriptors.map(\.name) == ["beta"])
    #expect(
      reconciled.warnings == [.duplicateSkillName(name: "alpha", directories: ["one", "two"])]
    )
  }

  @Test
  func aSkillsDirectorySymlinkedOutsideTheWorkspaceScansNothing() throws {
    // given - the whole skills/ directory is a link out, holding an otherwise valid skill.
    let root = try makeTemporaryRoot()
    let outside = try makeTemporaryRoot()
    defer {
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: outside)
    }
    try writeFile(
      atRelativePath: "elsewhere/summarize/SKILL.md",
      content: Self.validManifest,
      under: outside
    )
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("skills"),
      withDestinationURL: outside.appendingPathComponent("elsewhere")
    )
    let workspace = FileSystemWorkspace(root: root)

    // when
    let result = workspace.scanSkills()

    // then - skills/ anchors every per-skill check, so a linked-out one indexes nothing.
    #expect(result.descriptors.isEmpty)
    #expect(result.warnings == [.skillsDirectoryOutsideWorkspace])
  }
}
