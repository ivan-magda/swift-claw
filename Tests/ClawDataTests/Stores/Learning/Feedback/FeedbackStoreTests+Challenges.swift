import ClawCore
import Foundation
import Testing

@testable import ClawData

extension FeedbackStoreTests {
  @Test
  func challengeCASRejectsReplayExpiryAndStaleEpoch() throws {
    // given — each case reaches an independent predicate on a fresh live challenge
    for failure in ChallengeFailure.allCases {
      let env = try FeedbackStoreEnvironment.make()
      let expiry = failure == .expired ? env.now.addingTimeInterval(1) : nil
      let target = env.target(
        nonce: "failure-\(failure)",
        signal: .resultCorrection,
        subject: "41",
        expiresAt: expiry
      )
      try env.seedTargets([target], chunks: [])
      guard case .challengeOpened(let challenge) = try env.openChallenge(target) else {
        Issue.record("expected the challenge to open")
        continue
      }
      if failure == .staleEpoch {
        try env.setEpoch(2)
      }
      if failure == .replay {
        _ = try env.learning.consumeChallenge(id: challenge.id, payload: "first", now: env.now)
      }

      // when
      let outcome = try env.learning.consumeChallenge(
        id: challenge.id,
        payload: "second",
        now: failure == .expired ? target.expiresAt : env.now
      )

      // then — deleting this case's CAS predicate would append another event and revision
      #expect(outcome == failure.outcome)
      #expect(try env.eventCount() == (failure == .replay ? 1 : 0))
      #expect(try env.feedbackRevision() == (failure == .replay ? 1 : 0))
    }
  }
}

private enum ChallengeFailure: CaseIterable {
  case replay
  case expired
  case staleEpoch

  var outcome: FeedbackOutcome {
    switch self {
    case .replay:
      .alreadyConsumed
    case .expired:
      .expired
    case .staleEpoch:
      .staleEpoch
    }
  }
}
