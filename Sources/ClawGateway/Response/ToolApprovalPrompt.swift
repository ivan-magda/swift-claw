import ClawCore
import Foundation

/// The deterministic, gateway-authored approval prompt. Every owner-visible field is
/// authored HERE, never by the model, and the fully-resolved canonical target is never
/// truncated. Delivery-only: joined into the outbox payload, never stored as assistant history.
/// Exhaustive over `ApprovalReason` — a new approval kind cannot compile without owner-facing copy.
enum ToolApprovalPrompt {
  /// Everything the durable-approval prompt renders. The banners are decided by the suspend
  /// commit from the originating turn's taint state and the target's identity; the
  /// renderer stays a pure function of its input.
  struct Input: Sendable, Equatable {
    let recorded: RecordedToolAction
    /// The originating turn ingested untrusted content (TAINT banner).
    let taintBanner: Bool
    /// The canonical target is a file that steers a later turn (privileged-file banner).
    let privilegedFileBanner: Bool
    let isGroup: Bool

    init(
      recorded: RecordedToolAction,
      taintBanner: Bool,
      privilegedFileBanner: Bool,
      isGroup: Bool = false
    ) {
      self.recorded = recorded
      self.taintBanner = taintBanner
      self.privilegedFileBanner = privilegedFileBanner
      self.isGroup = isGroup
    }
  }

  /// The durable-approval prompt: a reason-keyed headline, the taint banner, the
  /// fully-resolved target, blast radius, the privileged-file banner, the tool-authored
  /// secret-redacted preview, and scan warnings — assembled in a fixed order so the owner can
  /// judge risk at a glance.
  static func text(for input: Input) -> String {
    let blocks =
      switch input.recorded.reason {
      case .askTier:
        toolBlocks(for: input)
      case .exfilTrifecta:
        toolBlocks(
          for: input,
          context: "This session holds private data and has read external content."
        )
      case .codeExec:
        toolBlocks(
          for: input,
          context: "Review the script and staged inputs before running it in a disposable sandbox."
        )
      case .coderSubmit:
        coderBlocks(for: input)
      }
    return TelegramCardMarkdown.paragraphs(blocks)
  }

  /// The prompt as ready-to-enqueue outbox chunks. One chunk in the common case; a prompt that
  /// exceeds a single Telegram message (a never-truncated URL can be arbitrarily long)
  /// splits grapheme-safely instead of parking one undeliverable row that would stall the shared
  /// outbox. The inline keyboard rides the FINAL chunk — the one ending with the tap instruction —
  /// and the suspend commit stamps `approval_id` onto exactly that keyboard-carrying chunk
  /// (`enqueuePromptChunks`), so button disarm keeps working across a split.
  static func chunks(for input: Input, chatID: Int64, nonce: String) -> [OutboxChunk] {
    let parts = TelegramCardMarkdown.split(text: text(for: input))
    return parts.enumerated().map { index, payload in
      OutboxChunk(
        stepIndex: index,
        chatID: chatID,
        payload: payload,
        payloadHash: ContentHash.fnv1a(payload),
        approvalID: nil,
        replyMarkup: index == parts.count - 1 ? ApprovalKeyboard.markup(nonce: nonce) : nil
      )
    }
  }
}

// MARK: - Prompt Composition

private extension ToolApprovalPrompt {
  static func toolBlocks(for input: Input, context: String? = nil) -> [String] {
    let recorded = input.recorded

    var blocks = [TelegramCardMarkdown.codeField(label: "Approve:", value: recorded.tool)]
    if let context {
      blocks.append(context)
    }
    // Fully resolved, never truncated: absolute path after symlink/`..` resolution, or
    // the full URL including query.
    let targetLabel = recorded.tool == BuiltinToolNames.fileWrite ? "Path:" : "Target:"
    blocks.append(
      TelegramCardMarkdown.codeField(label: targetLabel, value: recorded.canonicalTarget)
    )
    blocks.append(
      TelegramCardMarkdown.codeField(label: "Effect:", value: recorded.presentation.blastRadius)
    )

    if input.taintBanner {
      blocks.append("**TAINT:** \(taintDetail)")
    }
    if input.privilegedFileBanner {
      blocks.append("⚠️ **PRIVILEGED FILE:** \(privilegedFileDetail)")
    }

    if let preview = recorded.presentation.contentPreview {
      blocks.append("**Preview:**")
      blocks.append(TelegramCardMarkdown.indentedPreview(preview))
    }

    for warning in recorded.presentation.warnings {
      blocks.append("⚠️ \(warning)")
    }

    blocks.append(instructionText)

    return blocks
  }

  static func coderBlocks(for input: Input) -> [String] {
    let recorded = input.recorded
    var blocks = [
      "## Coder approval",
      "Delegate this task to native Codex. Review the complete task and publication scope.",
    ]

    if input.taintBanner {
      blocks.append("⚠ TAINT: \(taintDetail)")
    }
    if input.privilegedFileBanner {
      blocks.append("⚠ PRIVILEGED FILE: \(privilegedFileDetail)")
    }

    blocks.append(recorded.presentation.blastRadius)
    if let preview = recorded.presentation.contentPreview {
      blocks.append(preview)
    }

    for warning in recorded.presentation.warnings {
      blocks.append(TelegramCardMarkdown.field(label: "⚠ Native access", value: warning))
    }

    if input.isGroup {
      blocks.append("Any member of this group can approve or deny this one action.")
    }
    blocks.append(instructionText)

    return blocks
  }

  static let taintDetail =
    "this turn read external/untrusted content — inspect the target before approving."

  static let privilegedFileDetail = "this path feeds my system prompt / private-data tier."

  /// The closing line of every approval card.
  static let instructionText = "Tap Approve to allow this one action, or Deny to cancel."
}
