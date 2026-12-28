import ClawCore
import Foundation
import Testing

@testable import ClawTools

@Suite
struct MemoryWriteToolTests {
  private let tool = MemoryWriteTool(redactor: SecretRedactor(secretValues: []))

  private func arguments(_ json: String) -> JSONValue {
    JSONValue.parse(json) ?? .null
  }

  @Test
  func presentationRedactsConfiguredSecretValuesFromThePreview() {
    // given — the proposed text embeds an exact loaded secret (§12: exact-value redaction at the
    // outbound-reply boundary); the preview is otherwise verbatim
    let redactingTool = MemoryWriteTool(
      redactor: SecretRedactor(secretValues: ["tg-bot-token-123"])
    )
    let callArguments = arguments(
      #"{"text":"the bot token is tg-bot-token-123 on the pi","kind":"reference"}"#
    )

    // when
    let presentation = redactingTool.approvalPresentation(
      arguments: callArguments,
      canonicalTarget: "memory_item:reference:0000000000000000"
    )

    // then
    #expect(
      presentation.contentPreview == "the bot token is \(SecretRedactor.replacement) on the pi"
    )
  }

  @Test
  func executeIsAFailClosedStubOffTheApprovalPath() async {
    // given / when — ask-tier means the gate never allows a direct dispatch (§4.3); the real
    // insert is the waiter's fused transaction (§6.3)
    let payload = await tool.execute(
      arguments: arguments(#"{"text":"x","kind":"user"}"#),
      canonicalTarget: nil
    )

    // then
    #expect(payload.status == .error)
    #expect(payload.content.contains("approval"))
  }
}
