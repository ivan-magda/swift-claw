import ClawCore
import ClawTestSupport
import Foundation
import GRDB

@testable import ClawData

extension BoundRunEnvironment {
  func installTrial() throws {
    _ = try installTrial(jobID: jobID)
  }

  @discardableResult
  func installTrial(jobID: Int64) throws -> LearningTrialIdentity {
    let state = try TestLearningFixtures(writer: queue).seedArmedJob(jobID: jobID, now: now)
    let base = LessonSet.empty(jobID: jobID)
    let replacement = try LessonSet.canonical(
      jobID: jobID,
      lessons: ["Check the archive before answering"]
    )
    let manifest = CandidateSourceManifest(
      origin: .reflection,
      algorithm: .v1,
      jobID: jobID,
      epoch: state.epoch,
      triggerDigest: TriggerDigest(rawValue: SHA256Digest.hex("trial-trigger-\(jobID)")),
      triggerReason: .ownerCorrection,
      qualifyingIssueCodes: [],
      operationID: LearningOperationID(rawValue: "trial-fixture-operation"),
      carrierDigest: CarrierDigest(rawValue: SHA256Digest.hex("trial-carrier-\(jobID)")),
      resultDigest: ReflectionResultDigest(rawValue: SHA256Digest.hex("trial-result-\(jobID)")),
      baseDigest: base.digest,
      baseRevision: state.stableRevision,
      feedbackRevision: state.feedbackRevision,
      evidence: [],
      evaluations: [],
      feedback: [],
      predecessorCandidate: nil,
      predecessorFeedback: nil
    )
    let artifact = try CandidateArtifact(replacement: replacement, manifest: manifest)
    return try queue.write { db in
      try ScheduledLearningStoreGRDB.recordCandidateArtifact(db, artifact: artifact, now: now)
      try db.execute(
        sql: """
          INSERT INTO learning_trials(job_id, learning_epoch, base_digest, candidate_digest,
            generation, admitted_at, assignment_deadline, decision_deadline, max_assignments,
            consumed_assignments, cohort_cutoff, state, algorithm)
          VALUES (?, ?, ?, ?, 1, ?, ?, ?, 3, 0, ?, ?, ?)
          """,
        arguments: [
          jobID,
          state.epoch.value,
          base.digest.rawValue,
          artifact.digest.rawValue,
          EpochSecondCodec.epoch(now),
          EpochSecondCodec.epoch(now.addingTimeInterval(TrialAdmissionPolicy.assignmentWindow)),
          EpochSecondCodec.epoch(now.addingTimeInterval(TrialAdmissionPolicy.decisionWindow)),
          EpochSecondCodec.epoch(now),
          LearningTrialState.open.rawValue,
          LearningAlgorithm.v1.rawValue,
        ]
      )
      let trialID = db.lastInsertedRowID
      try db.execute(
        sql: "UPDATE job_learning_state SET open_trial_id = ? WHERE job_id = ?",
        arguments: [trialID, jobID]
      )
      try ScheduledLearningStoreGRDB.insertDecision(
        db,
        kind: AdmissionReceipt.kind,
        jobID: jobID,
        epoch: state.epoch,
        inputs: AdmissionDecisionInputs(candidateDigest: artifact.digest),
        result: AdmissionReceipt(
          candidateDigest: artifact.digest,
          replacementDigest: replacement.digest,
          trialID: trialID,
          generation: 1
        ),
        algorithm: .v1,
        now: now
      )
      return LearningTrialIdentity(
        trialID: trialID,
        jobID: jobID,
        epoch: state.epoch,
        generation: 1
      )
    }
  }

  func sealedTrialEvidence() throws -> SealedEvidence {
    try seal(runID: settledBoundRun())
  }

  func assignmentState(runID: Int64) throws -> TrialAssignmentState? {
    try queue.read { db in
      let raw = try String.fetchOne(
        db,
        sql: "SELECT state FROM trial_assignments WHERE run_id = ?",
        arguments: [runID]
      )
      return raw.flatMap(TrialAssignmentState.init(rawValue:))
    }
  }

  func assignment(runID: Int64) throws -> TrialAssignment? {
    switch try learning.recomputeAssignment(runID: runID, now: now) {
    case .notAssigned, .stale:
      return nil
    case .unchanged(let assignment), .updated(let assignment):
      return assignment
    }
  }

  func resetAssignmentCache(runID: Int64, state: TrialAssignmentState) throws {
    try queue.write { db in
      try db.execute(
        sql: """
          UPDATE trial_assignments
          SET state = ?, outcome = NULL, issue_codes = NULL, evaluation_digest = NULL,
            evaluation_required = 1, effective_feedback_revision = NULL, resolved_at = NULL
          WHERE run_id = ?
          """,
        arguments: [state.rawValue, runID]
      )
    }
  }
}
