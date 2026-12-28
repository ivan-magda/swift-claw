import ClawCore
import Foundation
import Testing

@testable import ClawTools

@Suite
struct SkillLoadToolTests {
  /// A real temp workspace (containment is realpath-based, so it needs real files) plus a sibling
  /// "outside" directory an escaping symlink can point at.
  private struct Fixture {
    let base: URL
    let root: URL
    let outside: URL
  }

  private func makeFixture() throws -> Fixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(
      "claw-skillload-\(UUID().uuidString)",
      isDirectory: true
    )
    let root = base.appendingPathComponent("workspace", isDirectory: true)
    let outside = base.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    return Fixture(base: base, root: root, outside: outside)
  }

  private func makeTool(
    root: URL,
    scan: SkillScanResult,
    secretValues: [String] = [],
    outputCapGraphemes: Int = ToolOutputCap.maxGraphemes
  ) -> SkillLoadTool {
    SkillLoadTool(
      workspaceRoot: root,
      scanSkills: {
        scan
      },
      redactor: SecretRedactor(secretValues: secretValues),
      outputCapGraphemes: outputCapGraphemes
    )
  }

  private func execute(_ tool: SkillLoadTool, name: String) async -> ToolPayload {
    await tool.execute(arguments: .object(["name": .string(name)]), canonicalTarget: nil)
  }

  private static let manifest = """
    ---
    name: summarize
    description: Summarize owner-provided text.
    ---
    # Summarize

    Keep it to three bullets.
    """

  @Test
  func aSymlinkedSkillsDirectoryPointingOutsideIsRefused() async throws {
    // given — the skills directory itself links out, so it cannot be its own containment boundary
    let fixture = try makeFixture()
    defer { try? FileManager.default.removeItem(at: fixture.base) }
    let escapee = fixture.outside.appendingPathComponent("elsewhere/summarize", isDirectory: true)
    try FileManager.default.createDirectory(at: escapee, withIntermediateDirectories: true)
    try Data(Self.manifest.utf8).write(to: escapee.appendingPathComponent("SKILL.md"))
    try FileManager.default.createSymbolicLink(
      at: fixture.root.appendingPathComponent("skills"),
      withDestinationURL: fixture.outside.appendingPathComponent("elsewhere")
    )
    let descriptor = SkillDescriptor(name: "summarize", description: "d", directory: escapee)
    let tool = makeTool(
      root: fixture.root,
      scan: SkillScanResult(descriptors: [descriptor], warnings: [])
    )

    // when
    let payload = await execute(tool, name: "summarize")

    // then
    #expect(payload.status == .error)
    #expect(payload.content.contains("outside the workspace"))
  }
}
