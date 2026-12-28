import ClawCore
import Foundation
import Testing

/// A group transcript is a room, not a monologue: every stored line says who spoke it, and no
/// speaker can dress their own name up as a second one.
@Suite
struct TranscriptAuthorTests {
  @Test
  func aNameCarryingTheSeparatorCannotClaimASecondSpeaker() {
    // given
    let author = TranscriptAuthor(displayName: "Ada: Grace", userID: 500)

    // when
    let stored = ChatMode.group.transcriptText("hello", author: author)

    // then — one separator in the line, so the label ends where the label ends
    #expect(stored == "Ada Grace: hello")
    #expect(stored.components(separatedBy: TranscriptAuthor.separator).count == 2)
  }
}
