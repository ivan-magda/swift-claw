import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct ApprovalStoreGRDBTests {
  private struct Fixture {
    let queue: DatabaseQueue
    let store: ApprovalStoreGRDB
  }

  /// Fresh in-memory DB with one session (id 1). Runs are seeded per-test so their state is
  /// exactly what each boot/orphan scenario needs.
  private func makeFixture() throws -> Fixture {
    let queue = try TestDatabase.make()
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO sessions(session_key, created_ts, updated_ts, tainted)
          VALUES ('tg:dm:7', ?, ?, 0)
          """,
        arguments: [Date(), Date()]
      )
    }
    return Fixture(queue: queue, store: ApprovalStoreGRDB(writer: queue))
  }

  /// Inserts a run in the given state and returns its id (approvals.run_id has an FK to runs).
  private func seedRun(_ queue: DatabaseQueue, state: RunState = .running) throws -> Int64 {
    try queue.write { db in
      try db.execute(
        sql: "INSERT INTO runs(session_id, state, created_ts, updated_ts) VALUES (1, ?, ?, ?)",
        arguments: [state.rawValue, Date(), Date()]
      )
      return db.lastInsertedRowID
    }
  }

  private func makeNewApproval(
    runID: Int64,
    nonce: String = "nonce-a",
    canonicalArgsJSON: String = #"{"path":"/w/plan.md"}"#,
    policyVersion: String = "pv16",
    observationMessageID: Int64 = 1,
    createdTs: Date,
    expiresTs: Date
  ) -> NewApproval {
    NewApproval(
      runID: runID,
      sessionID: 1,
      tool: "file_write",
      canonicalArgsJSON: canonicalArgsJSON,
      canonicalTarget: "/w/plan.md",
      argsHash: ApprovalArgsHash.sha256Hex(canonicalArgsJSON),
      policyVersion: policyVersion,
      ownerUserID: 7,
      nonce: nonce,
      observationMessageID: observationMessageID,
      toolCallID: "c1",
      reason: .askTier,
      createdTs: createdTs,
      expiresTs: expiresTs
    )
  }

  @discardableResult
  private func insert(_ queue: DatabaseQueue, _ newApproval: NewApproval) throws -> Int64 {
    try queue.write { db in
      try ApprovalStoreGRDB.insertApproval(db, newApproval)
    }
  }

  private struct AuditLine: Equatable {
    let actor: String
    let action: String
    let decision: String
  }

  private func audits(_ queue: DatabaseQueue) throws -> [AuditLine] {
    try queue.read { db in
      try Row.fetchAll(db, sql: "SELECT actor, action, decision FROM audit_events ORDER BY id").map
      { row in
        AuditLine(actor: row["actor"], action: row["action"], decision: row["decision"])
      }
    }
  }

  @Test
  func approveOfAnExpiredPendingRowReturnsExpiredRowUntouched() throws {
    // given — expires_ts already passed while still PENDING
    let env = try makeFixture()
    let runID = try seedRun(env.queue)
    let now = Date()
    let id = try insert(
      env.queue,
      makeNewApproval(
        runID: runID,
        createdTs: now.addingTimeInterval(-7200),
        expiresTs: now.addingTimeInterval(-3600)
      )
    )

    // when
    let outcome = try env.store.approve(id: id, currentPolicyVersion: "pv16", now: now)

    // then — the caller routes to the deny path; the row stays PENDING and nothing is audited
    #expect(outcome == .expiredRow)
    #expect(try env.store.approval(id: id)?.state == .pending)
    #expect(try audits(env.queue).isEmpty)
  }
}

// MARK: - Health + Store Wiring

extension ApprovalStoreGRDBTests {
  @Test
  func actorAuditFailureRollsBackGrant() throws {
    // given
    let env = try makeFixture()
    let runID = try seedRun(env.queue)
    let now = Date()
    let id = try insert(
      env.queue,
      makeNewApproval(runID: runID, createdTs: now, expiresTs: now.addingTimeInterval(3600))
    )
    try env.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER fail_actor_audit BEFORE INSERT ON audit_events
          WHEN NEW.actor_user_id IS NOT NULL
          BEGIN SELECT RAISE(ABORT, 'injected audit failure'); END
          """
      )
    }

    // when
    #expect(throws: StoreError.self) {
      try env.store.approve(
        id: id,
        currentPolicyVersion: "pv16",
        actor: ApprovalResolutionActor(actor: .groupMember, userID: 42),
        now: now
      )
    }

    // then
    #expect(try env.store.approval(id: id)?.state == .pending)
    #expect(try audits(env.queue).isEmpty)
  }
}
