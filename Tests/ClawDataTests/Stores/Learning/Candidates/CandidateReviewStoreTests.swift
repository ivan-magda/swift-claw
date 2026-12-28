import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct CandidateReviewStoreTests {
  @Test(arguments: ReviewCarrierMutation.allCases)
  func fabricatedReviewCapabilitiesAreRejectedAtomically(_ mutation: ReviewCarrierMutation) throws {
    // given
    let fixture = try AdmissionStoreFixture.make()
    let candidate = try fixture.persistedCandidate()
    _ = try fixture.env.learning.admitCandidate(
      digest: candidate.digest,
      redactor: SecretRedactor(secretValues: []),
      now: fixture.env.now
    )
    let valid = fixture.admittedReview(for: candidate)
    let forged = fixture.mutate(valid, mutation: mutation)
    let deliveries = try fixture.env.countRows(in: "outbound_deliveries")

    // when / then — removing the exact subject-kind comparison must not fall through to the
    // generic target writer, and removing the nonempty-payload guard must not accept an empty body
    // merely because its hash matches. Every malformed carrier is rejected at this boundary.
    #expect(throws: StoreError.unexpected("candidate review carrier is inconsistent")) {
      _ = try fixture.env.learning.commitCandidateReview(forged, now: fixture.env.now)
    }
    #expect(try fixture.env.countRows(in: "feedback_targets") == 0)
    #expect(try fixture.env.countRows(in: "outbound_deliveries") == deliveries)
  }

  @Test
  func reviewCommitClosesStateAndSourceRacesBeforeWriting() throws {
    // given
    let fixture = try AdmissionStoreFixture.make()
    let candidate = try fixture.persistedCandidate()
    _ = try fixture.env.learning.admitCandidate(
      digest: candidate.digest,
      redactor: SecretRedactor(secretValues: []),
      now: fixture.env.now
    )
    let review = fixture.admittedReview(for: candidate)
    let deliveries = try fixture.env.countRows(in: "outbound_deliveries")
    try fixture.env.advanceFeedbackRevision()

    // when / then — validating before the transaction would commit a stale keyboard after a race.
    #expect(throws: StoreError.self) {
      _ = try fixture.env.learning.commitCandidateReview(review, now: fixture.env.now)
    }
    #expect(try fixture.env.countRows(in: "feedback_targets") == 0)
    #expect(try fixture.env.countRows(in: "outbound_deliveries") == deliveries)
  }
}
