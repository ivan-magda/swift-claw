import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

@Suite
struct ApprovalExpiryServiceTests {
  private struct TickFixture {
    let queue: DatabaseQueue
    let store: ApprovalStoreGRDB
    let coordinator: ApprovalCoordinator
    let service: ApprovalExpiryService
  }

  /// A fresh in-memory DB with one session (id 1); the service wraps the REAL store + a REAL
  /// coordinator so the tick() tests assert on persisted rows AND the buffered coordinator signal.
  /// The sleep double is never reached in a tick() test but still SUSPENDS before throwing.
  private func makeTickFixture(now: Date) throws -> TickFixture {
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
    let store = ApprovalStoreGRDB(writer: queue)
    let coordinator = ApprovalCoordinator()
    let service = ApprovalExpiryService(
      approvals: store,
      coordinator: coordinator,
      now: {
        now
      },
      clock: ScriptedClock { _ in
        try? await Task.sleep(for: .milliseconds(1))
        throw CancellationError()
      },
      logger: TestLog.silent
    )
    return TickFixture(queue: queue, store: store, coordinator: coordinator, service: service)
  }

  /// Seeds a run (approvals.run_id has an FK to runs) and returns its id.
  private func seedRun(_ queue: DatabaseQueue) throws -> Int64 {
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO runs(session_id, state, created_ts, updated_ts)
          VALUES (1, ?, ?, ?)
          """,
        arguments: [RunState.awaitingApproval.rawValue, Date(), Date()]
      )
      return db.lastInsertedRowID
    }
  }

  /// Inserts a PENDING approval with explicit epoch-second timestamps (the v8 `approvals` columns
  /// are INTEGER epochs, so the sweep's `expires_ts <= now` compare is exact integer arithmetic).
  @discardableResult
  private func seedApproval(
    _ queue: DatabaseQueue,
    runID: Int64,
    nonce: String,
    createdEpoch: Int64,
    expiresEpoch: Int64
  ) throws -> Int64 {
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO approvals(run_id, session_id, state, tool, canonical_args, canonical_target,
            args_hash, policy_version, owner_user_id, nonce, observation_message_id, tool_call_id,
            reason, created_ts, expires_ts)
          VALUES (?, 1, 'PENDING', 'file_write', '{}', '/w/plan.md', 'h16', 'pv16', 7, ?, 1, 'c1',
            'ask_tier', ?, ?)
          """,
        arguments: [runID, nonce, createdEpoch, expiresEpoch]
      )
      return db.lastInsertedRowID
    }
  }

  @Test
  func tickExpiresPastDuePendingRowsAndSignalsTheirWaiters() async throws {
    // given — two runs: one approval already past its deadline, one still live (distinct runs so
    // the partial UNIQUE-PENDING index permits both)
    let now = Date(timeIntervalSince1970: 1_782_003_600)
    let fixture = try makeTickFixture(now: now)
    let expiredRun = try seedRun(fixture.queue)
    let liveRun = try seedRun(fixture.queue)
    let expiredID = try seedApproval(
      fixture.queue,
      runID: expiredRun,
      nonce: "n-expired",
      createdEpoch: 1_781_996_400,
      expiresEpoch: 1_782_000_000
    )
    let liveID = try seedApproval(
      fixture.queue,
      runID: liveRun,
      nonce: "n-live",
      createdEpoch: 1_782_003_000,
      expiresEpoch: 1_782_007_200
    )

    // when — one immediate sweep pass
    await fixture.service.tick()

    // then — the past-due row is EXPIRED in the DB and its waiter received denied(.expired); the
    // live row is untouched
    #expect(try fixture.store.approval(id: expiredID)?.state == .expired)
    #expect(try fixture.store.approval(id: liveID)?.state == .pending)
    #expect(await fixture.coordinator.awaitResolution(approvalID: expiredID) == .denied(.expired))
  }
}
