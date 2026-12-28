import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

/// The fire transaction is the one place exposure is granted, so it is the one place a trial
/// assignment may be consumed: a created run consumes one even when it later fails, and every
/// path that creates no run consumes none.
@Suite
struct FireBindingTests {
  @Test
  func assignmentInsertFailureRollsBackRunBindingCounterAndDrain() throws {
    // given
    let env = try FireBindingEnvironment.make(withOpenTrial: true, consumedAssignments: 2)
    try env.rejectAssignmentInserts()

    // when / then
    #expect {
      _ = try env.jobs.fireNow(jobID: env.jobID, now: env.due)
    } throws: { _ in
      true
    }
    let trial = try #require(try env.learning.openTrial(jobID: env.jobID))
    #expect(trial.state == .open)
    #expect(trial.consumedAssignments == 2)
    #expect(try env.assignmentCount() == 0)
    #expect(try env.bindingCount() == 0)
    #expect(try env.runCount() == 0)
  }
}

// MARK: - Environment

/// A migrated database holding one scheduled job, optionally armed with an open trial over a
/// two-lesson candidate set, plus the two stores the fire path fuses together.
private struct FireBindingEnvironment {
  static let assignmentLimit = 3
  static let assignmentWindow: TimeInterval = 30 * 24 * 60 * 60
  static let decisionWindow: TimeInterval = 37 * 24 * 60 * 60

  let queue: DatabaseQueue
  let jobs: ScheduledJobStoreGRDB
  let learning: ScheduledLearningStoreGRDB
  let jobID: Int64
  let due: Date

  static func make(
    withOpenTrial: Bool,
    consumedAssignments: Int,
    learningEnabled: Bool = true
  ) throws -> FireBindingEnvironment {
    let queue = try TestDatabase.make()
    let jobs = ScheduledJobStoreGRDB(writer: queue, learningEnabled: learningEnabled)
    let learning = ScheduledLearningStoreGRDB(writer: queue)
    let due = Date(timeIntervalSince1970: 1_782_000_600)
    let admittedAt = due.addingTimeInterval(-86_400)
    let job = try jobs.create(
      NewScheduledJob(
        ownerChatID: 777,
        label: "digest",
        prompt: "Summarize my unread items",
        recurrence: nil,
        timezone: "Europe/Berlin",
        nextOccurrence: due
      ),
      now: admittedAt
    )

    let candidate = try LessonSet.canonical(
      jobID: job.id,
      lessons: ["Check the archive before answering"]
    )
    if withOpenTrial {
      _ = try TestLearningFixtures(writer: queue).seedArmedJob(jobID: job.id, now: admittedAt)
      try openTrial(
        queue,
        jobID: job.id,
        candidate: candidate,
        admittedAt: admittedAt,
        consumedAssignments: consumedAssignments
      )
    }

    return FireBindingEnvironment(
      queue: queue,
      jobs: jobs,
      learning: learning,
      jobID: job.id,
      due: due
    )
  }

  func rowCount(in table: String) throws -> Int {
    try queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1
    }
  }

  func assignmentCount() throws -> Int {
    try rowCount(in: "trial_assignments")
  }

  func bindingCount() throws -> Int {
    try rowCount(in: "run_learning_bindings")
  }

  func runCount() throws -> Int {
    try rowCount(in: "runs")
  }

  func rejectAssignmentInserts() throws {
    try queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER reject_trial_assignment BEFORE INSERT ON trial_assignments
          BEGIN SELECT RAISE(ABORT, 'injected assignment failure'); END
          """
      )
    }
  }
}

// MARK: - Trial Fixture

private extension FireBindingEnvironment {
  /// The rows an admitted candidate leaves behind: its replacement lesson set, the frozen
  /// candidate record and the open trial that exposes it.
  static func openTrial(
    _ queue: DatabaseQueue,
    jobID: Int64,
    candidate: LessonSet,
    admittedAt: Date,
    consumedAssignments: Int
  ) throws {
    let baseDigest = LessonSet.empty(jobID: jobID).digest
    let manifest = CandidateSourceManifest(
      origin: .reflection,
      algorithm: .v1,
      jobID: jobID,
      epoch: LearningEpoch(1),
      triggerDigest: TriggerDigest(rawValue: SHA256Digest.hex("trigger-\(jobID)")),
      triggerReason: .ownerCorrection,
      qualifyingIssueCodes: [],
      operationID: LearningOperationID(rawValue: "fixture-operation"),
      carrierDigest: CarrierDigest(rawValue: SHA256Digest.hex("carrier-\(jobID)")),
      resultDigest: ReflectionResultDigest(rawValue: SHA256Digest.hex("result-\(jobID)")),
      baseDigest: baseDigest,
      baseRevision: StableRevision(0),
      feedbackRevision: FeedbackRevision(0),
      evidence: [],
      evaluations: [],
      feedback: [],
      predecessorCandidate: nil,
      predecessorFeedback: nil
    )
    let artifact = try CandidateArtifact(replacement: candidate, manifest: manifest)
    try queue.write { db in
      try ScheduledLearningStoreGRDB.recordCandidateArtifact(
        db,
        artifact: artifact,
        now: admittedAt
      )
      try db.execute(
        sql: """
          INSERT INTO learning_trials(job_id, learning_epoch, base_digest, candidate_digest,
            generation, admitted_at, assignment_deadline, decision_deadline, max_assignments,
            consumed_assignments, cohort_cutoff, state, algorithm)
          VALUES (?, 1, ?, ?, 1, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          jobID,
          baseDigest.rawValue,
          artifact.digest.rawValue,
          EpochSecondCodec.epoch(admittedAt),
          EpochSecondCodec.epoch(admittedAt.addingTimeInterval(assignmentWindow)),
          EpochSecondCodec.epoch(admittedAt.addingTimeInterval(decisionWindow)),
          assignmentLimit,
          consumedAssignments,
          EpochSecondCodec.epoch(admittedAt),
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
        epoch: LearningEpoch(1),
        inputs: AdmissionDecisionInputs(candidateDigest: artifact.digest),
        result: AdmissionReceipt(
          candidateDigest: artifact.digest,
          replacementDigest: candidate.digest,
          trialID: trialID,
          generation: 1
        ),
        algorithm: .v1,
        now: admittedAt
      )
    }
  }
}
