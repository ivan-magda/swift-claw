import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct V8MigrationTests {
  @Test
  func vEightUpgradesAPopulatedVSevenDatabase() throws {
    // given — a v7 database holding a session, a run, and a PENDING outbox row
    let queue = try ClawDatabase.makeInMemoryQueue()
    try ClawDatabase.migrator.migrate(queue, upTo: "v7")
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO sessions(session_key, created_ts, updated_ts, tainted)
          VALUES ('tg:dm:1', ?, ?, 0)
          """,
        arguments: [Date(), Date()]
      )
      try db.execute(
        sql: "INSERT INTO runs(session_id, state, created_ts, updated_ts) VALUES (1, 'DONE', ?, ?)",
        arguments: [Date(), Date()]
      )
      try db.execute(
        sql: """
          INSERT INTO outbound_deliveries(run_id, step_index, chat_id, dedup_key, payload,
            payload_hash, status, created_ts)
          VALUES (1, 0, 7, '1:0', 'hello', 'h', 'PENDING', ?)
          """,
        arguments: [Date()]
      )
    }

    // when
    try ClawDatabase.migrate(queue)

    // then — additive nullable columns: the old rows stay valid with NULL/default backfill
    let sessionFlag = try queue.read { db in
      try Bool.fetchOne(db, sql: "SELECT has_private_data FROM sessions WHERE id = 1")
    }
    #expect(sessionFlag == false)
    let runPolicy = try queue.read { db in
      try String.fetchOne(db, sql: "SELECT policy_version FROM runs WHERE id = 1")
    }
    #expect(runPolicy == nil)
    let outboundRow = try queue.read { db in
      try Row.fetchOne(
        db,
        sql: """
          SELECT status, approval_id, reply_markup FROM outbound_deliveries \
          WHERE dedup_key = '1:0'
          """
      )
    }
    #expect(outboundRow?["status"] == "PENDING")
    #expect((outboundRow?["approval_id"] as Int64?) == nil)
    #expect((outboundRow?["reply_markup"] as String?) == nil)
  }
}
