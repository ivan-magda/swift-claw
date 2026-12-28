import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawAgent

@Suite
struct ContextBuilderImageTests {
  @Test
  func aCaptionedPhotoRowWithNoCachedBytesSaysSoAndKeepsTheCaption() throws {
    // given — the commonest shape: the owner asked a question ABOUT the photo, and only the bytes
    // are gone. The marker leads the stored content, so the row is still recognizable as a photo.
    let stored = StoredMessage(
      role: .user,
      content: ImageMarkers.photoContent(caption: "Что это?"),
      provenance: .untrusted,
      image: nil
    )

    // when
    let rendered = try renderHistory([stored])

    // then — the notice is appended, never substituted: the caption is still the user's question
    let message = try #require(rendered.last)
    #expect(message.content.images.isEmpty)
    #expect(message.content.text.contains(ImageMarkers.unavailable))
    #expect(message.content.text.contains("Что это?"))
  }

  private func renderHistory(_ history: [StoredMessage]) throws -> [ChatMessage] {
    let builder = ContextBuilder(
      systemPrompt: SystemPrompt.minimal,
      workspace: EmptyWorkspace(),
      memoryStore: EmptyMemoryStore(),
      retriever: EmptyRetriever(),
      budget: .default,
      journalFiles: nil,
      journalPolicy: .disabled
    )
    let snapshot = SessionContextSnapshot(
      sessionKey: SessionKey.telegramDM(chatID: 42),
      history: history,
      historyMessageIDs: Array(1...Int64(history.count)),
      windowStartMessageID: nil,
      isTainted: false,
      hasPrivateData: false
    )

    return try builder.assemble(snapshot: snapshot, sessionID: 1, origin: .interactive).messages
  }
}
