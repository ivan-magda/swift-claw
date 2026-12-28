import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

/// Charge a new call on a migrated database, then replay its identity with different totals.
@Suite
struct V9PersistenceAcceptanceTests {
  private static let seededAt = Date(timeIntervalSince1970: 1_700_000_000)
  private static let legacySessionKey = "tg:dm:9"

  fileprivate struct Fixture {
    let root: URL
    let pool: DatabasePool
    let usage: UsageStoreGRDB
    let sessionID: Int64
    let runID: Int64
  }

  /// A v8 database upgraded to v9, with a fresh RUNNING run on the very session the legacy rows
  /// belong to — new work and migrated work share a session, which is what makes their interaction
  /// observable at all.
  private func makeMigratedLegacyRun() throws -> Fixture {
    let root = try makeTemporaryRoot(prefix: "claw-v9-acceptance")
    let pool = try ClawDatabase.makePool(path: root.appendingPathComponent("claw.sqlite").path)
    try Self.seedLegacyVEight(pool)

    try ClawDatabase.migrate(pool)

    let sessions = SessionMessageStoreGRDB(writer: pool)
    let claim = try sessions.claimAndPersistInbound(
      InboundMessage(
        updateID: 10,
        sessionKey: Self.legacySessionKey,
        chatID: 9,
        userID: 9,
        text: "save the plan",
        isEdited: false,
        journalAdmission: nil,
        ts: Self.seededAt
      )
    )
    let runs = RunStoreGRDB(writer: pool)
    let runID = try #require(claim.runID)
    _ = try #require(try runs.pickUp(runID: runID, now: Self.seededAt))

    return Fixture(
      root: root,
      pool: pool,
      usage: UsageStoreGRDB(writer: pool),
      sessionID: try #require(claim.sessionID),
      runID: runID
    )
  }

  // MARK: - Conflict Targeting At The Store Seam

  @Test
  func aReplayedCallIdentityIsSilencedAtTheTypedSeamAndKeepsTheStoredRow() throws {
    // given
    let env = try makeMigratedLegacyRun()
    defer { try? FileManager.default.removeItem(at: env.root) }
    try env.usage.recordUsage(Self.toolRoundUsage(env))

    // when — the same identity re-presented carrying different figures
    try env.usage.recordUsage(
      makeProviderUsage(
        runID: env.runID,
        sessionID: env.sessionID,
        callID: Self.toolCallID,
        promptTokens: 999,
        completionTokens: 999
      )
    )

    // then — no failure reaches the caller, one row stands, and it is the first attempt's: the
    // conflict resolves by doing nothing, not by overwriting what was already accounted for
    let stored = try Self.runUsageFigures(env)
    #expect(stored.count == 1)
    #expect(stored.first?.promptTokens == 100)
    #expect(stored.first?.completionTokens == 20)
  }
}

// MARK: - Turn Fixtures

private extension V9PersistenceAcceptanceTests {
  static let toolCallID = "call-tool-round"

  static func toolRoundUsage(_ env: Fixture) -> ProviderUsage {
    makeProviderUsage(
      runID: env.runID,
      sessionID: env.sessionID,
      callID: toolCallID,
      promptTokens: 100,
      completionTokens: 20,
      costUSD: 0.03,
      costSource: .priceFile,
      ts: seededAt
    )
  }
}

// MARK: - Legacy Fixture

private extension V9PersistenceAcceptanceTests {
  /// A pre-v9 database holding what this suite needs to observe surviving: a session later runs
  /// keep using, and usage rows the migration must give derived identities. Fidelity of the
  /// rebuild itself is `V9MigrationTests`' subject, not this one's.
  static func seedLegacyVEight(_ pool: DatabasePool) throws {
    try ClawDatabase.migrator.migrate(pool, upTo: "v8")
    try pool.write { db in
      try db.execute(
        sql: """
          INSERT INTO sessions(session_key, created_ts, updated_ts, tainted)
          VALUES (?, ?, ?, 0)
          """,
        arguments: [legacySessionKey, seededAt, seededAt]
      )
      try db.execute(
        sql: "INSERT INTO runs(session_id, state, created_ts, updated_ts) VALUES (1, 'DONE', ?, ?)",
        arguments: [seededAt, seededAt]
      )
      try db.execute(
        sql: """
          INSERT INTO messages(session_id, run_id, role, content, provenance, ts)
          VALUES (1, 1, 'assistant', 'the archived plan', 'trusted', ?)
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
}

// MARK: - Readback

private extension V9PersistenceAcceptanceTests {
  struct UsageFigures: Equatable {
    let promptTokens: Int
    let completionTokens: Int
  }

  static func runUsageFigures(_ env: Fixture) throws -> [UsageFigures] {
    try env.pool.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT prompt_tokens, completion_tokens FROM provider_usage
          WHERE run_id = ? ORDER BY id ASC
          """,
        arguments: [env.runID]
      ).map { row in
        UsageFigures(promptTokens: row["prompt_tokens"], completionTokens: row["completion_tokens"])
      }
    }
  }
}
