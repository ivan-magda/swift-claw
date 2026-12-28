import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct AdmissionStateStoreTests {
  @Test
  func corruptedAdmissionReceiptFailsClosedWithoutWriting() throws {
    // given
    let fixture = try AdmissionStoreFixture.make()
    let artifact = try fixture.persistedCandidate()
    let outcome = try fixture.env.learning.admitCandidate(
      digest: artifact.digest,
      redactor: SecretRedactor(secretValues: []),
      now: fixture.env.now
    )
    _ = try #require(outcome.admissionReceipt)
    try fixture.corruptAdmissionReceipt()
    let before = try fixture.rowCounts()

    // when / then — returning a receipt reconstructed only from the trial hides decision damage.
    #expect(throws: StoreError.self) {
      _ = try fixture.env.learning.admitCandidate(
        digest: artifact.digest,
        redactor: SecretRedactor(secretValues: []),
        now: fixture.env.now
      )
    }
    #expect(try fixture.rowCounts() == before)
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

extension AdmissionStoreFixture {
  struct RowCounts: Equatable {
    let lessons: Int
    let candidates: Int
    let trials: Int
    let decisions: Int
    let audits: Int
  }

  func rowCounts() throws -> RowCounts {
    RowCounts(
      lessons: try env.countRows(in: "lesson_sets"),
      candidates: try env.countRows(in: "learning_candidates"),
      trials: try env.countRows(in: "learning_trials"),
      decisions: try env.countRows(in: "learning_decisions"),
      audits: try admissionAuditCount()
    )
  }
}

// MARK: - Admission State Mutations

private extension AdmissionStoreFixture {
  func corruptAdmissionReceipt() throws {
    try env.queue.write { db in
      try db.execute(
        sql: "UPDATE learning_decisions SET result = ? WHERE kind = ?",
        arguments: [#"{"candidate_digest":"wrong"}"#, AdmissionReceipt.kind]
      )
    }
  }
}
