import ClawCore
import Foundation
import GRDB

@testable import ClawData

/// The sealing suite's shapes: a bound run whose evidence is frozen, one whose settlement is still
/// deferred, and the pickup-time surface freeze the sealer must read back instead of recomputing.
extension BoundRunEnvironment {
  static let pickupSkillSetDigest = "skills-as-of-pickup"

  /// A bound run picked up, frozen against `skillSetDigest`, then completed — so `settled_at` is
  /// written by the commit that won the state, exactly as an ordinary DONE turn does it.
  func settledBoundRun(
    skillSetDigest: String = BoundRunEnvironment.pickupSkillSetDigest
  ) throws -> Int64 {
    let runID = try runningBoundRun()
    try freezeSurface(runID: runID, skillSetDigest: skillSetDigest)
    _ = try runs.commitAssistantTurn(assistantTurn(runID: runID), now: now)
    return runID
  }

  func freezeSurface(runID: Int64, skillSetDigest: String) throws {
    try learning.freezeCompatibility(
      runID: runID,
      surface: RunSurface(
        toolCatalogDigest: "tools-v1",
        policyVersion: "pv16",
        skillSetDigest: skillSetDigest,
        configuredRoute: "openai-compatible/test-model"
      )
    )
  }

  func advanceJobEpoch() throws {
    try queue.write { db in
      try db.execute(
        sql: "UPDATE job_learning_state SET learning_epoch = learning_epoch + 1 WHERE job_id = ?",
        arguments: [jobID]
      )
    }
  }
}
