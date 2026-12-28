import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct TrialAssignmentResolutionTests {
  @Test
  func bootProjectsClaimedAndStartedAttemptsAsUnresolvedAfterRecovery() throws {
    // given
    let claimed = try trialEnvironment()
    let claimedEvidence = try claimed.sealedTrialEvidence()
    _ = try claimed.claim(claimed.evaluatorKey(for: claimedEvidence))
    try claimed.resetAssignmentCache(runID: claimedEvidence.runID, state: .primaryRunSettled)

    let started = try trialEnvironment()
    let startedEvidence = try started.sealedTrialEvidence()
    _ = try started.startedOperation(started.evaluatorKey(for: startedEvidence))
    try started.resetAssignmentCache(runID: startedEvidence.runID, state: .primaryRunSettled)

    // when
    _ = try claimed.learning.reconcileOperationsAtBoot(now: claimed.now.addingTimeInterval(1))
    _ = try started.learning.reconcileOperationsAtBoot(now: started.now.addingTimeInterval(1))

    // then — pending and interrupted-unknown are distinct operation states but neither settles
    // learning quality as neutral.
    #expect(try claimed.assignmentState(runID: claimedEvidence.runID) == .learningOutcomeUnresolved)
    #expect(try started.assignmentState(runID: startedEvidence.runID) == .learningOutcomeUnresolved)
  }

  func trialEnvironment() throws -> BoundRunEnvironment {
    let env = try BoundRunEnvironment.make()
    try env.installTrial()
    return env
  }
}

struct AssignmentCacheSnapshot: Equatable {
  let values: [DatabaseValue]
}

// MARK: - Assignment Reads

extension BoundRunEnvironment {
  func assignmentCacheSnapshot(runID: Int64) throws -> AssignmentCacheSnapshot {
    let columns = [
      "run_id",
      "trial_id",
      "job_id",
      "learning_epoch",
      "trial_generation",
      "assigned_at",
      "state",
      "outcome",
      "issue_codes",
      "evaluation_digest",
      "evaluation_required",
      "effective_feedback_revision",
      "resolved_at",
    ]
    return try queue.read { db in
      guard let row = try Row.fetchOne(
        db,
        sql: "SELECT * FROM trial_assignments WHERE run_id = ?",
        arguments: [runID]
      )
      else {
        throw StoreError.unexpected("fixture assignment is missing")
      }
      return AssignmentCacheSnapshot(
        values: columns.map { column in
          row[column] as DatabaseValue
        }
      )
    }
  }
}
