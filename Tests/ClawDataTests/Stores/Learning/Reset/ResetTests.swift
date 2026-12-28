import ClawCore
import Foundation
import Testing

@testable import ClawData

@Suite
struct ResetTests {
  @Test
  func firstResetRaisesTheExactBarrierAndInvalidatesOnlyTheJobScope() throws {
    // given
    let fixture = try ResetFixture.make()
    let stable = try fixture.installStableLessons(["Keep reset-secret-lesson out of receipts."])
    try fixture.setFeedbackRevision(7)
    let trialIDs = try fixture.seedOpenAndDrainingTrials(base: stable.digest)
    try fixture.clearTrialPointer()
    let otherJobID = try fixture.createOtherJob()
    try fixture.seedFeedbackControls(otherJobID: otherJobID)
    try fixture.seedOperations(otherJobID: otherJobID)
    let before = try fixture.state()

    // when
    let confirmed = try fixture.env.learning.applyReset(
      updateID: 9_001,
      jobID: fixture.env.jobID,
      now: fixture.env.now
    )

    // then — closing only the convenience pointer, current epoch, or current feedback rows leaves
    // an independently live path behind; the receipt also has to identify every operation class.
    let receipt = try #require(confirmed.appliedReceipt)
    let after = try fixture.state()
    #expect(confirmed.newlyClaimed)
    #expect(receipt.inputs.oldEpoch == before.epoch)
    #expect(receipt.inputs.oldStableDigest == stable.digest)
    #expect(receipt.inputs.oldStableRevision == before.stableRevision)
    #expect(receipt.inputs.feedbackRevisionAtCut == FeedbackRevision(7))
    #expect(receipt.inputs.priorOpenTrialID == nil)
    #expect(receipt.result.newEpoch == before.epoch.next())
    #expect(receipt.result.newStableRevision == before.stableRevision.next())
    #expect(receipt.result.emptyStableDigest == LessonSet.empty(jobID: fixture.env.jobID).digest)
    #expect(receipt.result.closedTrials.map(\.trialID) == trialIDs)
    #expect(receipt.result.invalidatedTargetCount == 2)
    #expect(receipt.result.invalidatedChallengeCount == 2)
    #expect(receipt.result.staleNoCallOperationIDs.map(\.rawValue) == ["op-claimed", "op-pending"])
    #expect(receipt.result.inFlightOperationIDs.map(\.rawValue) == ["op-started"])
    #expect(after.epoch == before.epoch.next())
    #expect(after.stableDigest == LessonSet.empty(jobID: fixture.env.jobID).digest)
    #expect(after.stableRevision == before.stableRevision.next())
    #expect(after.feedbackRevision == FeedbackRevision(7))
    #expect(after.openTrialID == nil)
    #expect(try fixture.closedTrialIDs() == trialIDs)
    #expect(
      try fixture.closedTrialReasons()
        == Array(repeating: LearningTrialCloseReason.learningReset.rawValue, count: 2)
    )
    #expect(try fixture.unconsumedTargetCount(jobID: fixture.env.jobID) == 0)
    #expect(
      try fixture.targetConsumptionEpochs(jobID: fixture.env.jobID)
        == Array(repeating: EpochSecondCodec.epoch(fixture.env.now), count: 2)
    )
    #expect(try fixture.unconsumedTargetCount(jobID: otherJobID) == 1)
    #expect(try fixture.liveChallengeCount(jobID: fixture.env.jobID) == 0)
    #expect(
      try fixture.challengeConsumptionEpochs(jobID: fixture.env.jobID)
        == Array(repeating: EpochSecondCodec.epoch(fixture.env.now), count: 2)
    )
    #expect(try fixture.unconsumedSupersededChallengeCount() == 1)
    #expect(try fixture.liveChallengeCount(jobID: otherJobID) == 1)
    #expect(try fixture.operation("op-pending") == .staleNoCall)
    #expect(try fixture.operation("op-claimed") == .staleNoCall)
    #expect(try fixture.operation("op-started") == .started)
    #expect(try fixture.operation("op-other") == .claimed)

    let audit = try fixture.resetAudit()
    #expect(audit.actor == AuditActor.owner.rawValue)
    #expect(audit.action == AuditAction.learningReset.rawValue)
    #expect(audit.tool == "/learning reset")
    #expect(audit.decision == "applied")
    #expect(audit.resultSize == 0)
    #expect(audit.runID == nil)
    #expect(audit.sessionID == fixture.env.sessionID)
    let auditArguments = try JSONDecoder().decode(
      ResetAuditArguments.self,
      from: Data(audit.args.utf8)
    )
    #expect(auditArguments.decisionID == receipt.decisionID)
    #expect(auditArguments.kind == ResetReceipt.kind)
    #expect(auditArguments.jobID == receipt.jobID)
    #expect(auditArguments.algorithm == receipt.algorithm)
    #expect(auditArguments.decidedAt == EpochSecondCodec.epoch(receipt.decidedAt))
    #expect(auditArguments.inputs == receipt.inputs)
    #expect(auditArguments.result == receipt.result)
    let auditObject = try #require(
      JSONSerialization.jsonObject(with: Data(audit.args.utf8)) as? [String: Any]
    )
    #expect(
      Set(auditObject.keys) == [
        "algorithm",
        "decided_at",
        "decision_id",
        "inputs",
        "job_id",
        "kind",
        "result",
      ]
    )
    #expect(audit.args.contains("reset-secret-lesson") == false)
    #expect(audit.args.contains("target-secret-nonce") == false)
    #expect(audit.args.contains("provider-secret-call") == false)
    let replay = try fixture.env.learning.applyReset(
      updateID: 9_018,
      jobID: fixture.env.jobID,
      now: fixture.env.now
    )
    #expect(replay.alreadyResetReceipt == receipt)
    #expect(try fixture.resetAuditCount() == 1)
  }

  @Test
  func finalAuditFailureRollsBackEveryResetEffectAndClaim() throws {
    // given
    let fixture = try ResetFixture.make()
    let stable = try fixture.installStableLessons(["Keep this until the transaction commits."])
    let trials = try fixture.seedOpenAndDrainingTrials(base: stable.digest)
    try fixture.failResetAudit()
    let before = try fixture.state()

    // when
    #expect(throws: StoreError.self) {
      _ = try fixture.env.learning.applyReset(
        updateID: 9_010,
        jobID: fixture.env.jobID,
        now: fixture.env.now
      )
    }

    // then — a reset decision or update claim committed before the audit cannot be retried
    // safely.
    #expect(try fixture.state() == before)
    #expect(try fixture.liveTrialIDs() == trials)
    #expect(try fixture.processed(updateID: 9_010) == false)
    #expect(try fixture.resetDecisionCount() == 0)
    try fixture.allowResetAudit()
    #expect(
      try fixture.env.learning.applyReset(
        updateID: 9_010,
        jobID: fixture.env.jobID,
        now: fixture.env.now
      ).appliedReceipt != nil
    )
  }

  @Test
  func lateEvaluatorResultClosesAndChargesWithoutPersistingItsProduct() throws {
    // given
    let fixture = try ResetFixture.make()
    let evidence = try fixture.env.sealedEvidence()
    let started = try fixture.env.startedOperation(fixture.env.evaluatorKey(for: evidence))
    let reset = try #require(
      try fixture.env.learning.applyReset(
        updateID: 9_011,
        jobID: fixture.env.jobID,
        now: fixture.env.now
      ).appliedReceipt
    )
    let result = fixture.env.result(
      for: started.id,
      evaluation: fixture.env.verdict(outcome: .reusableIssue)
    )

    // when
    let committed = try fixture.env.learning.finishOperation(result, now: fixture.env.now)
    let duplicate = try fixture.env.learning.finishOperation(result, now: fixture.env.now)

    // then — moving the epoch fence before usage loses real spend; omitting it stores stale
    // truth.
    #expect(committed)
    #expect(duplicate == false)
    #expect(try fixture.env.operationState(started.id) == .succeeded)
    #expect(try fixture.env.learningUsage(operationID: started.id).count == 1)
    #expect(try fixture.env.learning.evaluation(runID: evidence.runID) == nil)
    let repeatReset = try fixture.env.learning.applyReset(
      updateID: 9_019,
      jobID: fixture.env.jobID,
      now: fixture.env.now
    )
    #expect(repeatReset.alreadyResetReceipt == reset)
  }
}

// MARK: - Reset Receipt Inspection

private extension ConfirmedLearningResetResult {
  var appliedReceipt: ResetReceipt? {
    guard case .applied(let receipt) = outcome else {
      return nil
    }
    return receipt
  }

  var alreadyResetReceipt: ResetReceipt? {
    guard case .alreadyReset(let receipt) = outcome else {
      return nil
    }
    return receipt
  }
}

private struct ResetAuditArguments: Decodable {
  let decisionID: Int64
  let kind: String
  let jobID: Int64
  let algorithm: LearningAlgorithm
  let decidedAt: Int64
  let inputs: LearningResetDecisionInputs
  let result: LearningResetDecisionResult

  enum CodingKeys: String, CodingKey {
    case decisionID = "decision_id"
    case kind
    case jobID = "job_id"
    case algorithm
    case decidedAt = "decided_at"
    case inputs
    case result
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
