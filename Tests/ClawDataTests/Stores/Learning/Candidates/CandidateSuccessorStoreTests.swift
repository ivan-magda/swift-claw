import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct CandidateSuccessorStoreTests {
  @Test
  func anApprovedEditRevalidatesItsCompletePredecessorChain() throws {
    // given
    let fixture = try AdmissionStoreFixture.make()
    let predecessor = try fixture.persistedCandidate()
    let editPayload = #"{"lessons":["Keep only verified changes from the owner."]}"#
    let editControl = try fixture.env.appendFeedback(
      subjectKind: .candidate,
      subjectDigest: predecessor.digest.rawValue,
      signal: .candidateEdit,
      payload: editPayload
    )
    let edit = try fixture.env.learning.editCandidate(
      CandidateEdit(
        predecessorDigest: predecessor.digest,
        feedbackEventID: editControl.eventID,
        payload: Data(editPayload.utf8)
      ),
      redactor: SecretRedactor(secretValues: []),
      now: fixture.env.now
    )
    let edited = try #require(edit.awaitingArtifact)
    let approval = try fixture.env.appendFeedback(
      subjectKind: .candidate,
      subjectDigest: edited.digest.rawValue,
      signal: .candidateApprove
    )

    // when
    let outcome = try fixture.env.learning.approveCandidate(
      CandidateApproval(predecessorDigest: edited.digest, feedbackEventID: approval.eventID),
      redactor: SecretRedactor(secretValues: []),
      now: fixture.env.now
    )

    // then — validating only the immediate origin would not prove the inherited root provenance.
    let receipt = try #require(outcome.admissionReceipt)
    let admitted = try #require(try fixture.candidate(for: receipt.candidateDigest))
    #expect(admitted.manifest.predecessorCandidate == edited.digest)
    #expect(admitted.manifest.predecessorFeedback == approval)
    #expect(try fixture.env.countRows(in: "learning_candidates") == 3)
    #expect(try fixture.env.countRows(in: "learning_trials") == 1)
  }
}

// MARK: - Admission Outcome Inspection

private extension AdmissionOutcome {
  var admissionReceipt: AdmissionReceipt? {
    guard case .admitted(let receipt) = self else {
      return nil
    }
    return receipt
  }

  var awaitingArtifact: CandidateArtifact? {
    guard case .awaitingApproval(let artifact) = self else {
      return nil
    }
    return artifact
  }
}
