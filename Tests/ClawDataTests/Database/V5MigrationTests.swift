import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct V5MigrationTests {
  @Test
  func vFiveUpgradesAPopulatedVFourDatabase() throws {
    // given — a v4 database that already holds a message row
    let queue = try ClawDatabase.makeInMemoryQueue()
    try ClawDatabase.migrator.migrate(queue, upTo: "v4")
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
    }

    // when
    try ClawDatabase.migrate(queue)

    // then — the old row survives with NULL tool columns
    let row = try queue.read { db in
      try Row.fetchOne(
        db,
        sql: "SELECT content, tool_calls, tool_call_id FROM messages WHERE id = 1"
      )
    }
    #expect(row?["content"] == "old row")
    #expect((row?["tool_calls"] as String?) == nil)
    #expect((row?["tool_call_id"] as String?) == nil)
  }
}
