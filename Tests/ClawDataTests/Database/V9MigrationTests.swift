import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct V9MigrationTests {
  private static let seededAt = Date(timeIntervalSince1970: 1_700_000_000)

  // MARK: - Legacy Upgrade

  @Test
  func vNineCarriesEveryPopulatedVEightRowForward() throws {
    // given — a v8 database holding the shapes v9 rebuilds: messages with tool metadata plus
    // run-bound and run-less usage rows
    let queue = try ClawDatabase.makeInMemoryQueue()
    try Self.seedVEight(queue)

    // when
    try ClawDatabase.migrate(queue)

    // then — every message value survives the rebuild, ids included
    let messages = try queue.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM messages ORDER BY id")
    }
    try #require(messages.count == 3)
    #expect(messages[0]["id"] == 1)
    #expect(messages[0]["role"] == "user")
    #expect(messages[0]["content"] == "find the plan")
    #expect(messages[0]["provenance"] == "trusted")
    #expect((messages[0]["run_id"] as Int64?) == nil)
    #expect(messages[1]["id"] == 2)
    #expect(messages[1]["run_id"] == 1)
    #expect(messages[1]["tool_calls"] == #"[{"id":"call-1","name":"file_read"}]"#)
    #expect(messages[1]["prompt_tokens"] == 11)
    #expect(messages[1]["completion_tokens"] == 5)
    #expect(messages[2]["id"] == 3)
    #expect(messages[2]["role"] == "tool")
    #expect(messages[2]["tool_call_id"] == "call-1")
    #expect(messages[2]["provenance"] == "untrusted")

    // and the state pair arrives null on every carried-forward row
    for message in messages {
      #expect((message["provider_state_issuer"] as String?) == nil)
      #expect((message["provider_state"] as Data?) == nil)
    }

    // and every usage value survives, the run-less row's NULL run_id included
    let usage = try queue.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM provider_usage ORDER BY id")
    }
    try #require(usage.count == 2)
    #expect(usage[0]["id"] == 1)
    #expect(usage[0]["run_id"] == 1)
    #expect(usage[0]["session_id"] == 1)
    #expect(usage[0]["model"] == "gpt-4o")
    #expect(usage[0]["prompt_tokens"] == 11)
    #expect(usage[0]["completion_tokens"] == 5)
    #expect(usage[0]["cost_usd"] == 0.004)
    #expect(usage[0]["cost_source"] == "price_file")
    #expect(usage[0]["is_estimated"] == false)
    #expect(usage[1]["id"] == 2)
    #expect((usage[1]["run_id"] as Int64?) == nil)
    #expect(usage[1]["model"] == "gpt-4o-mini")
    #expect(usage[1]["cost_source"] == "heuristic")
    #expect(usage[1]["is_estimated"] == true)
    #expect(usage[0]["provider_call_id"] == "legacy:1")
    #expect(usage[1]["provider_call_id"] == "legacy:2")

    // The rebuilt index must also find messages written before the migration.
    let matched = try queue.read { db in
      try Int64.fetchAll(
        db,
        sql: "SELECT rowid FROM messages_fts WHERE messages_fts MATCH 'plan OR observation'"
      )
    }
    #expect(Set(matched) == [1, 3])
  }

  @Test
  func vOneDatabaseUpgradesToVNineKeepingItsRowsAndReachingTheFullSchema() throws {
    // given — the oldest shipped schema, holding rows only its three tables can hold
    let queue = try ClawDatabase.makeInMemoryQueue()
    try ClawDatabase.migrator.migrate(queue, upTo: "v1")
    try queue.write { db in
      try db.execute(
        sql: "INSERT INTO allowlist(user_id, added_at) VALUES (7, ?)",
        arguments: [Self.seededAt]
      )
      try db.execute(
        sql: "INSERT INTO processed_updates(update_id, claimed_at) VALUES (42, ?)",
        arguments: [Self.seededAt]
      )
      try db.execute(sql: "INSERT INTO update_cursor(id, last_update_id) VALUES (1, 42)")
    }

    // when
    try ClawDatabase.migrate(queue)

    // then — the pre-existing rows survive every rebuild between v1 and v9
    let owner = try queue.read { db in
      try Int64.fetchOne(db, sql: "SELECT user_id FROM allowlist")
    }
    #expect(owner == 7)
    let claimed = try queue.read { db in
      try Int64.fetchOne(db, sql: "SELECT update_id FROM processed_updates")
    }
    #expect(claimed == 42)
    let cursor = try queue.read { db in
      try Int64.fetchOne(db, sql: "SELECT last_update_id FROM update_cursor")
    }
    #expect(cursor == 42)

    // and the schema the later migrations build is fully present
    let messageColumns = Set(try SchemaInspection.columnNames(queue, table: "messages"))
    #expect(messageColumns.isSuperset(of: ["provider_state_issuer", "provider_state"]))
    let usageColumns = try SchemaInspection.columnNames(queue, table: "provider_usage")
    #expect(usageColumns.contains("provider_call_id"))
  }

  @Test
  func aMessageWrittenAfterTheRebuildTracksInsertUpdateAndDelete() throws {
    // given
    let queue = try ClawDatabase.makeInMemoryQueue()
    try Self.seedVEight(queue)
    try ClawDatabase.migrate(queue)

    // when
    let messageID = try queue.write { db -> Int64 in
      try Self.insertMessage(db, content: "postmigration needle", issuer: nil, state: nil)
      return db.lastInsertedRowID
    }

    // then — the insert trigger indexed it against its own row id
    let indexed = try queue.read { db in
      try Int64.fetchOne(
        db,
        sql: "SELECT rowid FROM messages_fts WHERE messages_fts MATCH 'postmigration'"
      )
    }
    #expect(indexed == messageID)

    // when
    try queue.write { db in
      try db.execute(
        sql: "UPDATE messages SET content = 'renamed needle' WHERE id = ?",
        arguments: [messageID]
      )
    }

    // then
    let oldContentCount = try queue.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM messages_fts WHERE messages_fts MATCH 'postmigration'"
      )
    }
    let updated = try queue.read { db in
      try Int64.fetchOne(
        db,
        sql: "SELECT rowid FROM messages_fts WHERE messages_fts MATCH 'renamed'"
      )
    }
    #expect(oldContentCount == 0)
    #expect(updated == messageID)

    // when
    try queue.write { db in
      try db.execute(sql: "DELETE FROM messages WHERE id = ?", arguments: [messageID])
    }

    // then
    let remaining = try queue.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM messages_fts WHERE messages_fts MATCH 'renamed'"
      )
    }
    #expect(remaining == 0)
  }
}

// MARK: - Legacy Fixtures

private extension V9MigrationTests {
  /// A v8 database holding exactly the shapes the v9 rebuild must carry across: a session, a run,
  /// messages with tool metadata, and both a run-bound and a run-less usage row.
  static func seedVEight(_ queue: DatabaseQueue) throws {
    try ClawDatabase.migrator.migrate(queue, upTo: "v8")
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO sessions(session_key, created_ts, updated_ts, tainted)
          VALUES ('tg:dm:7', ?, ?, 0)
          """,
        arguments: [seededAt, seededAt]
      )
      try db.execute(
        sql: "INSERT INTO runs(session_id, state, created_ts, updated_ts) VALUES (1, 'DONE', ?, ?)",
        arguments: [seededAt, seededAt]
      )
      try db.execute(
        sql: """
          INSERT INTO messages(session_id, run_id, role, content, provenance, ts)
          VALUES (1, NULL, 'user', 'find the plan', 'trusted', ?)
          """,
        arguments: [seededAt]
      )
      try db.execute(
        sql: """
          INSERT INTO messages(session_id, run_id, role, content, provenance, ts, prompt_tokens,
            completion_tokens, tool_calls)
          VALUES (1, 1, 'assistant', 'reading it now', 'trusted', ?, 11, 5, ?)
          """,
        arguments: [seededAt, #"[{"id":"call-1","name":"file_read"}]"#]
      )
      try db.execute(
        sql: """
          INSERT INTO messages(session_id, run_id, role, content, provenance, ts, tool_call_id)
          VALUES (1, 1, 'tool', 'observation payload', 'untrusted', ?, 'call-1')
          """,
        arguments: [seededAt]
      )
      try db.execute(
        sql: """
          INSERT INTO provider_usage(run_id, session_id, model, prompt_tokens, completion_tokens,
            cost_usd, cost_source, is_estimated, ts)
          VALUES (1, 1, 'gpt-4o', 11, 5, 0.004, 'price_file', 0, ?)
          """,
        arguments: [seededAt]
      )
      try db.execute(
        sql: """
          INSERT INTO provider_usage(run_id, session_id, model, prompt_tokens, completion_tokens,
            cost_usd, cost_source, is_estimated, ts)
          VALUES (NULL, 1, 'gpt-4o-mini', 7, 2, 0.001, 'heuristic', 1, ?)
          """,
        arguments: [seededAt]
      )
    }
  }

  static func insertMessage(
    _ db: Database,
    content: String = "state carrier",
    issuer: String?,
    state: Data?
  ) throws {
    try db.execute(
      sql: """
        INSERT INTO messages(session_id, role, content, provenance, ts, provider_state_issuer,
          provider_state)
        VALUES (1, 'assistant', ?, 'trusted', ?, ?, ?)
        """,
      arguments: [content, seededAt, issuer, state]
    )
  }
}
