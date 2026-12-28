import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct ExchangeCommitTests {
  private struct Fixture {
    let queue: DatabaseQueue
    let runs: RunStoreGRDB
    let sessionID: Int64
    let runID: Int64
  }

  /// One RUNNING run with its inbound user message, ready to commit against.
  private func makeRunningFixture() throws -> Fixture {
    let queue = try TestDatabase.make()
    let sessions = SessionMessageStoreGRDB(writer: queue)
    let claim = try sessions.claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: "tg:dm:7",
        chatID: 7,
        userID: 7,
        text: "read a page",
        isEdited: false,
        journalAdmission: nil,
        ts: Date()
      )
    )
    let runs = RunStoreGRDB(writer: queue)
    let runID = claim.runID ?? 0
    _ = try #require(try runs.pickUp(runID: runID, now: Date()))
    return Fixture(queue: queue, runs: runs, sessionID: claim.sessionID ?? 0, runID: runID)
  }

  private func makeUsage(_ fixture: Fixture) -> ProviderUsage {
    makeProviderUsage(runID: fixture.runID, sessionID: fixture.sessionID)
  }

  private func makeExchange() -> ToolExchange {
    ToolExchange(
      assistantContent: "let me fetch that",
      toolCalls: [
        ToolCall(id: "c1", name: "web_fetch", argumentsJSON: #"{"url":"https://e.example/"}"#),
      ],
      observations: [
        ToolObservation(
          callID: "c1",
          toolName: "web_fetch",
          content: "raw page text",
          status: .ok,
          ingestedUntrusted: true
        ),
      ]
    )
  }

  private func isTainted(_ fixture: Fixture) throws -> Bool {
    try fixture.queue.read { db in
      try Bool.fetchOne(
        db,
        sql: "SELECT tainted FROM sessions WHERE id = ?",
        arguments: [fixture.sessionID]
      ) ?? false
    }
  }

  @Test
  func cancelledArbitrationArmStillTaints() throws {
    // given — /stop won the race (rev.1 M1: CANCELLED taints)
    let fixture = try makeRunningFixture()
    _ = try CommandStoreGRDB(writer: fixture.queue).applyStop(
      updateID: 100,
      sessionKey: SessionKey.telegramDM(chatID: 7),
      now: Date()
    )
    let turn = AssistantTurn(
      runID: fixture.runID,
      sessionID: fixture.sessionID,
      chatID: 7,
      content: "late",
      usage: makeUsage(fixture),
      chunks: [OutboxChunk(stepIndex: 0, chatID: 7, payload: "late", payloadHash: "h")],
      exchanges: [makeExchange()],
      setTainted: true,
      journalCapture: nil
    )

    // when
    let result = try fixture.runs.commitAssistantTurn(turn, now: Date())

    // then — usage recorded, no reply/exchange rows, taint SET
    #expect(result == .usageRecordedAfterTerminal)
    #expect(try isTainted(fixture))
    let messageCount = try fixture.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages") ?? -1
    }
    #expect(messageCount == 1)  // only the inbound user message
  }

  @Test
  func supersededArbitrationArmNeverRetaints() throws {
    // given — /new won the race; detaint already ran (rev.1 M1: SUPERSEDED skips)
    let fixture = try makeRunningFixture()
    _ = try CommandStoreGRDB(writer: fixture.queue).applyNew(
      updateID: 100,
      sessionKey: SessionKey.telegramDM(chatID: 7),
      journalScope: nil,
      now: Date()
    )
    let turn = AssistantTurn(
      runID: fixture.runID,
      sessionID: fixture.sessionID,
      chatID: 7,
      content: "late",
      usage: makeUsage(fixture),
      chunks: [OutboxChunk(stepIndex: 0, chatID: 7, payload: "late", payloadHash: "h")],
      setTainted: true,
      journalCapture: nil
    )

    // when
    let result = try fixture.runs.commitAssistantTurn(turn, now: Date())

    // then — the fresh window stays untainted
    #expect(result == .usageRecordedAfterTerminal)
    #expect(try isTainted(fixture) == false)
  }
}
