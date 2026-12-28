import ClawAgent
import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawGateway

@Suite
struct TurnRunnerImageAttachTests {
  private let alpha = ImagePart(data: ImageFixtures.jpeg, mediaType: .jpeg, width: 640, height: 480)

  private let beta = ImagePart(
    data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
    mediaType: .png,
    width: 320,
    height: 240
  )

  @Test
  func eachImageStaysOnItsOwnMessageThroughTheRowsSanitizingDrops() throws {
    // given — a leading orphaned tool row, which sanitizing drops and every later position shifts by
    let snapshot = SessionContextSnapshot(
      sessionKey: SessionKey.telegramDM(chatID: 42),
      history: [
        StoredMessage(role: .tool, content: "orphan", provenance: .untrusted, toolCallID: "gone"),
        StoredMessage(role: .user, content: "first caption", provenance: .untrusted),
        StoredMessage(role: .assistant, content: "an answer", provenance: .trusted),
        StoredMessage(role: .user, content: "second caption", provenance: .untrusted),
      ],
      historyMessageIDs: [10, 11, 12, 13],
      windowStartMessageID: nil,
      isTainted: false,
      hasPrivateData: false
    )

    // when
    let enriched = TurnRunner.attach([11: alpha, 13: beta], to: snapshot)
    let result = try makeBuilder().assemble(snapshot: enriched, sessionID: 1, origin: .interactive)

    // then — each image sits on the row it arrived on, and survives into that row's rendered message
    #expect(enriched.history.map(\.image) == [nil, alpha, nil, beta])
    let first = try #require(
      result.messages.first { message in
        message.content.text.contains("first caption")
      }
    )
    #expect(first.content.images == [alpha])
    let second = try #require(
      result.messages.first { message in
        message.content.text.contains("second caption")
      }
    )
    #expect(second.content.images == [beta])
  }

  private func makeBuilder() -> ContextBuilder {
    ContextBuilder(
      systemPrompt: SystemPrompt.minimal,
      workspace: EmptyWorkspace(),
      memoryStore: EmptyMemoryStore(),
      retriever: EmptyRetriever(),
      budget: .default,
      journalFiles: nil,
      journalPolicy: .disabled
    )
  }
}
