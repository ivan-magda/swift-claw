import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct V6MigrationTests {
  @Test
  func vSixUpgradesAPopulatedVFiveDatabase() throws {
    // given — a v5 database that already holds a session, a message, and a run
    let queue = try ClawDatabase.makeInMemoryQueue()
    try ClawDatabase.migrator.migrate(queue, upTo: "v5")
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO sessions(session_key, created_ts, updated_ts, tainted) \
          VALUES ('tg:dm:1', ?, ?, 0)
          """,
        arguments: [Date(), Date()]
      )
      try db.execute(
        sql: """
          INSERT INTO messages(session_id, role, content, provenance, ts) \
          VALUES (1, 'user', 'old row', 'trusted', ?)
          """,
        arguments: [Date()]
      )
      try db.execute(
        sql: """
          INSERT INTO runs(session_id, state, created_ts, updated_ts, trigger_message_id)
          VALUES (1, 'DONE', ?, ?, 1)
          """,
        arguments: [Date(), Date()]
      )
    }

    // when
    try ClawDatabase.migrate(queue)

    // then — the old run is backfilled by the column default, with no job linkage
    let runRow = try queue.read { db in
      try Row.fetchOne(db, sql: "SELECT origin, job_id FROM runs WHERE id = 1")
    }
    #expect(runRow?["origin"] == "interactive")
    #expect((runRow?["job_id"] as Int64?) == nil)

    // and a scheduled_jobs insert works against the upgraded schema
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO scheduled_jobs(owner_chat_id, label, prompt, recurrence, timezone,
            next_occurrence, status, created_ts, updated_ts)
          VALUES (7, 'digest', 'Summarize my unread items', NULL, 'Europe/Berlin',
            1782000000, 'ACTIVE', 1781990000, 1781990000)
          """
      )
    }
    let status = try queue.read { db in
      try String.fetchOne(db, sql: "SELECT status FROM scheduled_jobs WHERE id = 1")
    }
    #expect(status == "ACTIVE")
  }
}
