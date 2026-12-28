import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawTools

@Suite
struct FileReadToolTests {
  @Test
  func redactsExactSecretValuesFromContent() async throws {
    // given
    let root = try makeTemporaryRoot(prefix: "file-read")
    defer { try? FileManager.default.removeItem(at: root) }
    let tool = FileReadTool(
      workspaceRoot: root,
      redactor: SecretRedactor(secretValues: ["tok-secret-1"])
    )
    try Data("the token is tok-secret-1 ok".utf8).write(to: root.appendingPathComponent("leak.md"))

    // when
    let payload = await tool.execute(
      arguments: .object(["path": .string("leak.md")]),
      canonicalTarget: nil
    )

    // then
    #expect(payload.content == "the token is [REDACTED:secret-value] ok")
  }
}
