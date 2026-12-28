import ClawCore
import Foundation
import Testing

@testable import ClawGateway

@Suite
struct ToolApprovalPromptTests {
  private func recorded(
    tool: String,
    target: String,
    reason: ApprovalReason,
    blastRadius: String,
    preview: String? = nil,
    warnings: [String] = []
  ) -> RecordedToolAction {
    RecordedToolAction(
      tool: tool,
      canonicalArgsJSON: "{}",
      argsHash: "hash16hash16hash",
      canonicalTarget: target,
      reason: reason,
      presentation: ToolApprovalPresentation(
        blastRadius: blastRadius,
        contentPreview: preview,
        warnings: warnings
      )
    )
  }

  @Test
  func fullyResolvedURLTargetIsNeverTruncated() {
    // given — a long URL with a query string (§5.4: full URL, never model-truncated)
    let target = "https://example.com/a/b/c?token=abcdefghijklmnop&next=2&page=3"
    let input = ToolApprovalPrompt.Input(
      recorded: recorded(
        tool: "web_fetch",
        target: target,
        reason: .exfilTrifecta,
        blastRadius: "egress to example.com"
      ),
      taintBanner: true,
      privilegedFileBanner: false
    )

    // when
    let text = ToolApprovalPrompt.text(for: input)

    // then
    #expect(text.contains("**Target:** `\(target)`"))
    #expect(text.contains("holds private data"))
  }

  @Test
  func coderConsentChunksKeepKeyboardAfterAllArguments() {
    // given
    let task = String(repeating: "Complete task 👨‍👩‍👧‍👦\n", count: 3_000)
    let preview =
      "### Task\n\n" + TelegramCardMarkdown.literal(task) + "\n\n### Instructions\n\n"
      + TelegramCardMarkdown.literal("Last instruction <keep>")
    let input = ToolApprovalPrompt.Input(
      recorded: recorded(
        tool: CoderToolNames.submit,
        target: "/workspace/repository",
        reason: .coderSubmit,
        blastRadius: TelegramCardMarkdown.field(label: "Source", value: "/workspace/repository"),
        preview: preview
      ),
      taintBanner: false,
      privilegedFileBanner: false,
      isGroup: true
    )

    // when
    let chunks = ToolApprovalPrompt.chunks(for: input, chatID: 7, nonce: "coder-nonce")

    // then
    #expect(chunks.count > 1)
    #expect(
      chunks.allSatisfy { chunk in
        chunk.payload.count <= ReplySplitter.limit
          && chunk.payloadHash == ContentHash.fnv1a(chunk.payload)
      }
    )
    #expect(chunks.map(\.payload).joined(separator: "\n\n") == ToolApprovalPrompt.text(for: input))
    #expect(chunks.map(\.stepIndex) == Array(0..<chunks.count))
    #expect(
      chunks.dropLast().allSatisfy { chunk in
        chunk.replyMarkup == nil
      }
    )
    #expect(chunks.last?.payload.contains("Last instruction &lt;keep&gt;") == true)
    #expect(chunks.last?.payload.contains("Any member of this group") == true)
    #expect(chunks.last?.replyMarkup != nil)
  }
}
