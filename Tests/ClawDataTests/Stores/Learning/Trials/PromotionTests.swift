import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct PromotionTests {
  @Test
  func completeCohortAndReplay() throws {
    // given
    let env = try BoundRunEnvironment.promotionEnvironment()
    let first = try env.positiveTrialRun()
    let second = try env.positiveTrialRun()
    try env.recordRunFeedback(runID: first, signal: .resultUseful, updateID: 799)
    let trial = try #require(try env.learning.openTrial(jobID: env.jobID))
    let revision = try env.currentLearningState().feedbackRevision

    // when
    let receipt = try #require(
      try env.learning.applyTrialDecision(
        .promote,
        trial: trial,
        feedbackRevision: revision,
        now: env.now
      )
    )
    let replay = try env.learning.applyTrialDecision(
      .promote,
      trial: trial,
      feedbackRevision: revision,
      now: env.now
    )

    // then
    #expect(receipt.result == .promoted)
    #expect(Set(receipt.cohort.map(\.runID)) == [first, second])
    #expect(
      receipt.cohort.allSatisfy { support in
        support.outcome == .positive
      }
    )
    let ownerSupport = receipt.cohort.first { support in
      support.runID == first
    }
    #expect(ownerSupport?.evaluationRequired == false)
    #expect(replay == receipt)
    #expect(try env.currentLearningState().stableDigest == trial.replacementDigest)
    #expect(try env.learning.openTrial(jobID: env.jobID) == nil)
  }

  @Test
  func promotionIsAtomic() throws {
    // given
    let env = try BoundRunEnvironment.promotionEnvironment()
    _ = try env.positiveTrialRun()
    _ = try env.positiveTrialRun()
    let trial = try #require(try env.learning.openTrial(jobID: env.jobID))
    try env.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER fail_promotion BEFORE UPDATE OF stable_lesson_set_digest
          ON job_learning_state BEGIN SELECT RAISE(ABORT, 'injected disk failure'); END
          """
      )
    }

    // when
    #expect(throws: StoreError.self) {
      try env.learning.applyTrialDecision(
        .promote,
        trial: trial,
        feedbackRevision: FeedbackRevision(0),
        now: env.now
      )
    }

    // then
    #expect(try env.currentLearningState().stableDigest == trial.baseDigest)
    #expect(try env.learning.openTrial(jobID: env.jobID) != nil)
    #expect(try env.terminalDecisionCount() == 0)
  }
}

extension BoundRunEnvironment {
  static func promotionEnvironment() throws -> Self {
    let env = try make()
    let fixture = AdmissionStoreFixture(env: env)
    let artifact = try fixture.persistedCandidate()
    guard case .admitted = try env.learning.admitCandidate(
      digest: artifact.digest,
      redactor: SecretRedactor(secretValues: []),
      now: env.now
    )
    else {
      throw StoreError.unexpected("promotion fixture admission failed")
    }
    return env
  }

  func positiveTrialRun() throws -> Int64 {
    let sealed = try sealedTrialEvidence()
    let operation = try startedOperation(evaluatorKey(for: sealed))
    _ = try learning.finishOperation(
      result(for: operation.id, evaluation: verdict(outcome: .noIssue, issueCodes: [])),
      now: now
    )
    return sealed.runID
  }
}

extension BoundRunEnvironment {
  func terminalDecisionCount() throws -> Int {
    try queue.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM learning_decisions WHERE kind = ?",
        arguments: [LearningDecisionKind.trial.rawValue]
      ) ?? 0
    }
  }

  func promoteTrial() throws -> DecisionReceipt {
    let trial = try #require(try learning.openTrial(jobID: jobID))
    return try #require(
      try learning.applyTrialDecision(
        .promote,
        trial: trial,
        feedbackRevision: try currentLearningState().feedbackRevision,
        now: now
      )
    )
  }
}
