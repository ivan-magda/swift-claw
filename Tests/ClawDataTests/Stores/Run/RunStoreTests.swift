import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct RunStoreTests {
  private struct Fixture {
    let queue: DatabaseQueue

    let runs: RunStoreGRDB
    let usage: UsageStoreGRDB
    let outbox: OutboxStoreGRDB

    let sessionID: Int64
    let seedRunID: Int64
  }

  private func fixture() throws -> Fixture {
    let queue = try TestDatabase.make()
    let sessions = SessionMessageStoreGRDB(writer: queue)
    let claim = try sessions.claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: SessionKey.telegramDM(chatID: 42),
        chatID: 42,
        userID: 42,
        text: "hi",
        isEdited: false,
        journalAdmission: nil,
        ts: Date()
      )
    )
    let sessionID = try #require(claim.sessionID)
    let seedRunID = try #require(claim.runID)
    return Fixture(
      queue: queue,
      runs: RunStoreGRDB(writer: queue),
      usage: UsageStoreGRDB(writer: queue),
      outbox: OutboxStoreGRDB(writer: queue),
      sessionID: sessionID,
      seedRunID: seedRunID
    )
  }

  private func usage(runID: Int64, sessionID: Int64) -> ProviderUsage {
    makeProviderUsage(runID: runID, sessionID: sessionID, completionTokens: 20, isEstimated: true)
  }

  @Test
  func assistantCommitAfterSupersedeRecordsUsageOnly() throws {
    // given
    let env = try fixture()
    _ = try CommandStoreGRDB(writer: env.queue).applyNew(
      updateID: 100,
      sessionKey: SessionKey.telegramDM(chatID: 42),
      journalScope: nil,
      now: Date()
    )
    let turn = AssistantTurn(
      runID: env.seedRunID,
      sessionID: env.sessionID,
      chatID: 42,
      content: "answer",
      usage: usage(runID: env.seedRunID, sessionID: env.sessionID),
      chunks: [OutboxChunk(stepIndex: 0, chatID: 42, payload: "answer", payloadHash: "h")],
      journalCapture: nil
    )

    // when
    let result = try env.runs.commitAssistantTurn(turn, now: Date())
    try env.runs.failRun(runID: env.seedRunID, cause: .providerFailure, now: Date())

    // then
    let state = try #require(
      try env.queue.read { db in
        try String.fetchOne(
          db,
          sql: "SELECT state FROM runs WHERE id = ?",
          arguments: [env.seedRunID]
        )
      }
    )
    #expect(state == RunState.superseded.rawValue)
    #expect(try env.outbox.pendingOutbound().isEmpty)
    let usageCount = try #require(
      try env.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM provider_usage")
      }
    )
    let assistantCount = try #require(
      try env.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages WHERE role = 'assistant'")
      }
    )
    #expect(result == .usageRecordedAfterTerminal)
    #expect(usageCount == 1)
    #expect(assistantCount == 0)
  }

  @Test
  func commitAssistantTurnRollsBackEntirelyWhenTheOutboxInsertAborts() throws {
    // given
    let env = try fixture()
    let runID = env.seedRunID
    _ = try #require(try env.runs.pickUp(runID: runID, now: Date()))
    try env.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER boom BEFORE INSERT ON outbound_deliveries \
          BEGIN SELECT RAISE(ABORT, 'boom'); END
          """
      )
    }
    let turn = AssistantTurn(
      runID: runID,
      sessionID: env.sessionID,
      chatID: 42,
      content: "answer",
      usage: usage(runID: runID, sessionID: env.sessionID),
      chunks: [OutboxChunk(stepIndex: 0, chatID: 42, payload: "answer", payloadHash: "h")],
      journalCapture: nil
    )

    // when / then — the commit throws and writes NOTHING: no assistant message, run still RUNNING,
    // no provider_usage (F6 atomicity — all four side effects share one transaction)
    #expect(throws: (any Error).self) {
      _ = try env.runs.commitAssistantTurn(turn, now: Date())
    }
    let assistantCount = try #require(
      try env.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages WHERE role = 'assistant'")
      }
    )
    let state = try #require(
      try env.queue.read { db in
        try String.fetchOne(db, sql: "SELECT state FROM runs WHERE id = ?", arguments: [runID])
      }
    )
    let usageCount = try #require(
      try env.queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM provider_usage")
      }
    )
    #expect(assistantCount == 0)
    #expect(state == RunState.running.rawValue)  // NOT flipped to DONE
    #expect(usageCount == 0)
  }

  // MARK: - Terminal Usage Idempotency

  @Test
  func aLateTerminalRowIsRecordedEvenWhenAnEarlierRoundAlreadySpent() throws {
    // given — a cancelled run whose tool loop already recorded round one's spend mid-flight. The
    // run-wide guard this replaces refused exactly this row, silently dropping the terminal
    // round's spend for every run whose loop got past its first round.
    let env = try fixture()
    _ = try #require(try env.runs.pickUp(runID: env.seedRunID, now: Date()))
    try env.usage.recordUsage(
      makeProviderUsage(
        runID: env.seedRunID,
        sessionID: env.sessionID,
        callID: "call-round-1",
        promptTokens: 10,
        completionTokens: 20,
        costUSD: 0.004
      )
    )
    _ = try CommandStoreGRDB(writer: env.queue).applyStop(
      updateID: 100,
      sessionKey: SessionKey.telegramDM(chatID: 42),
      now: Date()
    )

    // when — the terminal round's commit arrives after the cancellation
    let result = try env.runs.commitAssistantTurn(
      terminalTurn(env, callID: "call-round-2", promptTokens: 7, completionTokens: 3, costUSD: 0.5),
      now: Date()
    )

    // then
    #expect(result == .usageRecordedAfterTerminal)
    #expect(try usageRowCount(env) == 2)

    // and the totals are the sum of both rounds, not the late row overwriting the first
    let totals = try runTotals(env)
    #expect(totals.input == 17)
    #expect(totals.output == 23)
    #expect(abs(totals.cost - 0.504) < 1e-9)
  }

  @Test
  func replayingTheTerminalCommitChangesNeitherTotalsNorDayBudgets() throws {
    // given — a cancelled run whose terminal commit already landed
    let env = try fixture()
    _ = try #require(try env.runs.pickUp(runID: env.seedRunID, now: Date()))
    _ = try CommandStoreGRDB(writer: env.queue).applyStop(
      updateID: 100,
      sessionKey: SessionKey.telegramDM(chatID: 42),
      now: Date()
    )
    let turn = terminalTurn(
      env,
      callID: "call-round-1",
      promptTokens: 7,
      completionTokens: 3,
      costUSD: 0.5
    )
    #expect(try env.runs.commitAssistantTurn(turn, now: Date()) == .usageRecordedAfterTerminal)
    let totalsAfterFirst = try runTotals(env)

    // when — the identical commit is re-presented
    let replay = try env.runs.commitAssistantTurn(turn, now: Date())

    // then — the unique key absorbs it: no row, no total change, no day debit
    #expect(replay == .ignored)
    #expect(try usageRowCount(env) == 1)
    let totalsAfterReplay = try runTotals(env)
    #expect(totalsAfterReplay.input == totalsAfterFirst.input)
    #expect(totalsAfterReplay.output == totalsAfterFirst.output)
    #expect(totalsAfterReplay.cost == totalsAfterFirst.cost)
    let (tokens, cost) = try env.usage.todayTokensAndCost(now: Date())
    #expect(tokens == 10)
    #expect(abs(cost - 0.5) < 1e-9)
  }

  @Test
  func corruptOriginFailsClosedAtPickup() throws {
    // given — a PENDING run whose origin left the vocabulary
    let queue = try TestDatabase.make()
    let sessions = SessionMessageStoreGRDB(writer: queue)
    let runs = RunStoreGRDB(writer: queue)
    let claim = try sessions.claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: SessionKey.telegramDM(chatID: 42),
        chatID: 42,
        userID: 42,
        text: "hello",
        isEdited: false,
        journalAdmission: nil,
        ts: Date(timeIntervalSince1970: 1)
      )
    )
    let runID = try #require(claim.runID)
    try queue.write { db in
      try db.execute(sql: "UPDATE runs SET origin = 'webhook' WHERE id = ?", arguments: [runID])
    }

    // when / then — pickUp throws and the transaction rolls back: the run stays PENDING
    #expect(throws: StoreError.self) {
      _ = try runs.pickUp(runID: runID, now: Date(timeIntervalSince1970: 10))
    }
    let state = try queue.read { db in
      try String.fetchOne(db, sql: "SELECT state FROM runs WHERE id = ?", arguments: [runID])
    }
    #expect(state == RunState.pending.rawValue)
  }
}

// MARK: - Terminal Usage Helpers

private extension RunStoreTests {
  /// The turn a tool loop's terminal round commits, named by the call it accounts for.
  private func terminalTurn(
    _ env: Fixture,
    callID: String,
    promptTokens: Int,
    completionTokens: Int,
    costUSD: Double
  ) -> AssistantTurn {
    AssistantTurn(
      runID: env.seedRunID,
      sessionID: env.sessionID,
      chatID: 42,
      content: "answer",
      usage: makeProviderUsage(
        runID: env.seedRunID,
        sessionID: env.sessionID,
        callID: callID,
        promptTokens: promptTokens,
        completionTokens: completionTokens,
        costUSD: costUSD
      ),
      chunks: [OutboxChunk(stepIndex: 0, chatID: 42, payload: "answer", payloadHash: "h")],
      journalCapture: nil
    )
  }

  private func usageRowCount(_ env: Fixture) throws -> Int {
    try env.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM provider_usage") ?? -1
    }
  }

  private func runTotals(_ env: Fixture) throws -> (input: Int, output: Int, cost: Double) {
    let row = try #require(
      try env.queue.read { db in
        try Row.fetchOne(
          db,
          sql: "SELECT input_tokens, output_tokens, cost_usd FROM runs WHERE id = ?",
          arguments: [env.seedRunID]
        )
      }
    )
    return (row["input_tokens"], row["output_tokens"], row["cost_usd"])
  }
}
