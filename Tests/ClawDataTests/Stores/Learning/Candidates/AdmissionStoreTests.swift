import ClawCore
import Foundation
import Testing

@testable import ClawData

@Suite
struct AdmissionStoreTests {
  @Test
  func replayAndConcurrentAdmissionReturnOneDurableOutcome() async throws {
    // given
    let fixture = try AdmissionStoreFixture.make()
    let artifact = try fixture.persistedCandidate()
    let learning = fixture.env.learning
    let now = fixture.env.now

    // when
    let outcomes = try await withThrowingTaskGroup(of: AdmissionOutcome.self) { group in
      for _ in 0..<8 {
        group.addTask {
          try learning.admitCandidate(
            digest: artifact.digest,
            redactor: SecretRedactor(secretValues: []),
            now: now
          )
        }
      }
      var values: [AdmissionOutcome] = []
      for try await value in group {
        values.append(value)
      }
      return values
    }

    // then — removing writer serialization or replay detection duplicates a trial or receipt.
    let receipts = outcomes.compactMap(\.admissionReceipt)
    #expect(receipts.count == 8)
    #expect(
      receipts.allSatisfy { receipt in
        receipt == receipts.first
      }
    )
    #expect(try fixture.env.countRows(in: "learning_trials") == 1)
    #expect(try fixture.env.countRows(in: "learning_decisions") == 1)
    #expect(try fixture.admissionAuditCount() == 1)
  }

  @Test
  func invalidOrSecretEditBytesNeverReachCandidateOrLessonRows() throws {
    // given
    let fixture = try AdmissionStoreFixture.make()
    let predecessor = try fixture.persistedCandidate()
    let payload = Data(#"{"lessons":["loaded-secret"]}"#.utf8)
    let control = try fixture.env.appendFeedback(
      subjectKind: .candidate,
      subjectDigest: predecessor.digest.rawValue,
      signal: .candidateEdit,
      payload: #"{"lessons":["loaded-secret"]}"#
    )
    let candidateCount = try fixture.env.countRows(in: "learning_candidates")
    let lessonCount = try fixture.env.countRows(in: "lesson_sets")

    // when
    let outcome = try fixture.env.learning.editCandidate(
      CandidateEdit(
        predecessorDigest: predecessor.digest,
        feedbackEventID: control.eventID,
        payload: payload
      ),
      redactor: SecretRedactor(secretValues: ["loaded-secret"]),
      now: fixture.env.now
    )

    // then — validating after either insert would durably copy the loaded credential.
    #expect(outcome == .rejected(.secretLeak))
    #expect(try fixture.env.countRows(in: "learning_candidates") == candidateCount)
    #expect(try fixture.env.countRows(in: "lesson_sets") == lessonCount)
  }

  @Test
  func lateAdmissionFailureAlsoRollsBackAnApprovalSuccessor() throws {
    // given
    let fixture = try AdmissionStoreFixture.make()
    let predecessor = try fixture.persistedCandidate()
    let control = try fixture.env.appendFeedback(
      subjectKind: .candidate,
      subjectDigest: predecessor.digest.rawValue,
      signal: .candidateApprove
    )
    try fixture.failAdmissionAudit()

    // when
    #expect(throws: StoreError.self) {
      _ = try fixture.env.learning.approveCandidate(
        CandidateApproval(predecessorDigest: predecessor.digest, feedbackEventID: control.eventID),
        redactor: SecretRedactor(secretValues: []),
        now: fixture.env.now
      )
    }

    // then — a nested successor write must share the trial/receipt/audit rollback boundary.
    #expect(try fixture.env.countRows(in: "learning_candidates") == 1)
    #expect(try fixture.env.countRows(in: "learning_trials") == 0)
    #expect(try fixture.env.countRows(in: "learning_decisions") == 0)
  }
}

// MARK: - Admission Receipt Inspection

private extension AdmissionOutcome {
  var admissionReceipt: AdmissionReceipt? {
    guard case .admitted(let receipt) = self else {
      return nil
    }
    return receipt
  }
}
