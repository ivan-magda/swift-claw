import Foundation
import Testing

@testable import ClawCore

@Suite
struct VoiceTranscriptArbiterTests {
  @Test
  func unscoredCandidatesCannotRescueAScoredFieldBelowTheFloor() {
    // given — once any lane produced a measurable score, an unmeasurable lane must not win
    let unscored = ScoredTranscript(text: "no data", confidence: nil)
    let garbage = ScoredTranscript(text: ", , ,", confidence: 0.02)

    // when
    let winner = VoiceTranscriptArbiter.winner(among: [unscored, garbage])

    // then
    #expect(winner == nil)
  }
}
