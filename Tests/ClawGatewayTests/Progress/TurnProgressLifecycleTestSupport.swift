import ClawCore
import ClawTelegram
import ClawTestSupport
import Foundation

@testable import ClawGateway

actor LifecycleDrafts: RichDraftStreaming {
  nonisolated let firstSeen = AsyncGate()
  nonisolated let waitingSeen = AsyncGate()
  private(set) var firstDraftID: Int64?

  func sendDraft(chatID: Int64, draftID: Int64, markdown: String) -> Bool {
    if firstDraftID == nil {
      firstDraftID = draftID
      firstSeen.open()
    }
    if markdown.contains("Waiting for your approval") {
      waitingSeen.open()
    }
    return true
  }
}

struct ApprovedProgressTool: Tool {
  let started = AsyncGate()
  let release = AsyncGate()
  let timeout: Duration = .seconds(60)

  var definition: ToolDefinition {
    ToolDefinition(
      name: "progress_write",
      description: "Write",
      parameters: .object([:]),
      metadataProvenance: .trusted,
      egressClass: .none,
      riskLevel: .ask
    )
  }

  func canonicalTarget(arguments: JSONValue) -> CanonicalTargetResolution? {
    .resolved("write")
  }

  func execute(arguments: JSONValue, canonicalTarget: String?) async -> ToolPayload {
    started.open()
    await release.wait()
    return ToolPayload(content: "saved", status: .ok, ingestedUntrusted: false)
  }
}

// MARK: - Stop Acknowledgement

func stoppedTransport(signal: AsyncGate, markupEditGate: AsyncGate? = nil) -> RecordingTransport {
  RecordingTransport(
    markupEditGate: markupEditGate,
    onSend: { text in
      if text == CommandReplies.stopped {
        signal.open()
      }
    }
  )
}

// MARK: - Draft Presentation

func makePresentations(
  drafts: any RichDraftStreaming,
  outbox: any OutboxStore,
  draftIDs: any DraftIDStore
) -> TurnPresentationRegistry {
  TurnPresentationRegistry(
    streamingEnabled: true,
    progressEnabled: true,
    renderer: TelegramProgressRenderer(actionEmojisEnabled: false),
    drafts: drafts,
    typing: RecordingTyping(),
    outbox: outbox,
    draftIDs: draftIDs,
    secretValues: [],
    clock: ScriptedClock.compressed(parkingAt: .seconds(1))
  )
}
