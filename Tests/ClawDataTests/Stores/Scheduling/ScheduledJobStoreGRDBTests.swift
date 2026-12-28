import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

// Cycle A-E `@Test` methods live in same-type extensions below purely to keep each extension's
// body under the project's `type_body_length` gate; this is still one `@Suite` with one set of
// shared fixtures/helpers declared here.
@Suite
struct ScheduledJobStoreGRDBTests {
  // Whole-second fixtures: the store persists occurrence instants as epoch-second INTEGERs.
  private let baseNow = Date(timeIntervalSince1970: 1_782_000_000)
  private let dueFirst = Date(timeIntervalSince1970: 1_782_000_600)
  private let dueNext = Date(timeIntervalSince1970: 1_782_087_000)
  private let dueThird = Date(timeIntervalSince1970: 1_782_173_400)

  private func makeStore() throws -> (store: ScheduledJobStoreGRDB, queue: DatabaseQueue) {
    let queue = try TestDatabase.make()
    return (ScheduledJobStoreGRDB(writer: queue), queue)
  }

  private func weekdayEnvelope() -> RecurrenceEnvelope {
    SchedulingRuleFixtures.weekdayEnvelope(zone: TimeZone(identifier: "Europe/Berlin") ?? .gmt)
  }

  @discardableResult
  private func makeJob(
    _ store: ScheduledJobStoreGRDB,
    recurrence: RecurrenceEnvelope?,
    next: Date,
    now: Date,
    label: String = "digest"
  ) throws -> ScheduledJob {
    try store.create(
      NewScheduledJob(
        ownerChatID: 777,
        label: label,
        prompt: "Summarize my unread items",
        recurrence: recurrence,
        timezone: "Europe/Berlin",
        nextOccurrence: next
      ),
      now: now
    )
  }

  private func count(
    _ queue: DatabaseQueue,
    sql: String,
    arguments: StatementArguments = StatementArguments()
  ) throws -> Int {
    try queue.read { db in
      try Int.fetchOne(db, sql: sql, arguments: arguments) ?? -1
    }
  }

  private func auditCount(_ queue: DatabaseQueue, action: AuditAction) throws -> Int {
    try count(
      queue,
      sql: "SELECT COUNT(*) FROM audit_events WHERE action = ?",
      arguments: [action.rawValue]
    )
  }

  private func windowStart(_ queue: DatabaseQueue, sessionID: Int64) throws -> Int64? {
    try queue.read { db in
      try Int64.fetchOne(
        db,
        sql: "SELECT window_start_message_id FROM sessions WHERE id = ?",
        arguments: [sessionID]
      )
    }
  }
}

// MARK: - Cycle B: the fused claim (KEYSTONE)

extension ScheduledJobStoreGRDBTests {
  @Test
  func concurrentClaimsAllowExactlyOneWinner() async throws {
    // given — a real writer race on a file-backed WAL pool, not the serialized test queue
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "claw-sched-\(UUID().uuidString)",
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let pool = try ClawDatabase.makePool(path: directory.appendingPathComponent("claw.sqlite").path)
    try ClawDatabase.migrate(pool)
    let store = ScheduledJobStoreGRDB(writer: pool)
    let job = try makeJob(store, recurrence: weekdayEnvelope(), next: dueFirst, now: baseNow)
    let fireTime = dueFirst.addingTimeInterval(30)
    let claimDue = dueFirst
    let claimNext = dueNext

    // when — two tasks race the same (job, due)
    let claims = await withTaskGroup(of: ClaimedFire?.self) { group in
      for _ in 0..<2 {
        group.addTask {
          try? store.claimAndFire(
            jobID: job.id,
            due: claimDue,
            fireAt: claimDue,
            nextOccurrence: claimNext,
            now: fireTime
          )
        }
      }
      var collected: [ClaimedFire?] = []
      for await claim in group {
        collected.append(claim)
      }
      return collected
    }

    // then — exactly one winner AND exactly one run row (a swallowed error cannot fake this:
    // zero fires would leave zero runs and zero winners; two would leave two)
    #expect(
      claims.compactMap { claim in
        claim
      }.count == 1
    )
    let runCount = try await pool.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM runs") ?? -1
    }
    #expect(runCount == 1)
    #expect(try store.job(id: job.id)?.nextOccurrence == dueNext)
  }
}

// MARK: - Cycle C: scheduler_state, run-now, misfire

extension ScheduledJobStoreGRDBTests {
  /// A ticker that decided to skip while another decided to fire must not do both to the same
  /// occurrence. Sharing `advanceOccurrence` makes that structural rather than behavioural, so this
  /// is a guard against the two verbs re-growing separate predicates — each verb's own stale-due
  /// test would still pass while cross-verb contention silently stopped working.
  @Test
  func aMisfireSkipLosesToAFireClaimOnTheSameOccurrence() throws {
    // given
    let (store, queue) = try makeStore()
    let job = try makeJob(store, recurrence: weekdayEnvelope(), next: dueFirst, now: baseNow)

    // when — the claim advances first, then a skip arrives holding the same stale due
    let claimed = try store.claimAndFire(
      jobID: job.id,
      due: dueFirst,
      fireAt: dueFirst,
      nextOccurrence: dueNext,
      now: dueFirst
    )
    let skipped = try store.skipMisfire(
      jobID: job.id,
      due: dueFirst,
      nextOccurrence: dueNext,
      skippedCount: 3,
      now: dueFirst.addingTimeInterval(60)
    )

    // then — the fire stands and the skip changed nothing, state and audit included
    #expect(claimed != nil)
    #expect(skipped == false)
    let after = try store.job(id: job.id)
    #expect(after?.nextOccurrence == dueNext)
    #expect(after?.lastFiredAt == dueFirst)
    #expect(try count(queue, sql: "SELECT COUNT(*) FROM runs") == 1)
    #expect(try auditCount(queue, action: .jobMisfire) == 0)
    #expect(try store.schedulerState().lastMisfireAt == nil)
  }
}

// MARK: - Cycle G: overlapping fires skipped while a prior run is live

extension ScheduledJobStoreGRDBTests {
  @Test
  func overlappingJobFireIsSkippedWhileThePriorRunIsLive() throws {
    // given — a first fire whose PENDING run is still live (parked, e.g. on an approval)
    let (store, queue) = try makeStore()
    let job = try makeJob(store, recurrence: weekdayEnvelope(), next: dueFirst, now: baseNow)
    let firstFire = try #require(
      try store.claimAndFire(
        jobID: job.id,
        due: dueFirst,
        fireAt: dueFirst,
        nextOccurrence: dueNext,
        now: dueFirst
      )
    )
    let windowBeforeSecond = try windowStart(queue, sessionID: firstFire.sessionID)

    // when — the next occurrence claims while the prior run is still live
    let secondFire = try store.claimAndFire(
      jobID: job.id,
      due: dueNext,
      fireAt: dueNext,
      nextOccurrence: dueThird,
      now: dueNext
    )

    // then — skipped: nil returned, no second run, the window did not advance past the parked
    // run's rows, and the skip is audited
    #expect(secondFire == nil)
    #expect(
      try count(
        queue,
        sql: "SELECT COUNT(*) FROM runs WHERE session_id = ?",
        arguments: [firstFire.sessionID]
      ) == 1
    )
    #expect(try windowStart(queue, sessionID: firstFire.sessionID) == windowBeforeSecond)
    #expect(try auditCount(queue, action: .jobOverlapSkipped) == 1)

    // and last_fired_at still records the prior REAL fire (dueFirst), not the skipped occurrence's
    // fireAt (dueNext) — a skip creates no run, so it must not move the fire clock
    #expect(try store.job(id: job.id)?.lastFiredAt == dueFirst)

    // and the parked run's trigger is still inside its context window
    let snapshot = try SessionMessageStoreGRDB(writer: queue).loadContextSnapshot(
      sessionID: firstFire.sessionID,
      throughMessageID: firstFire.triggerMessageID,
      limit: 50
    )
    #expect(snapshot.history.map(\.content) == ["Summarize my unread items"])
  }
}
