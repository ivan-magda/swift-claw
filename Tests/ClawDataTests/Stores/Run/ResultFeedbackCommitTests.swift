import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct ResultFeedbackCommitTests {
  @Test
  func outboxAbortRollsBackTheFeedbackTargetAndAssistantCommit() throws {
    // given — target insertion succeeds, then the first owner-delivery insert aborts
    let env = try BoundRunEnvironment.make()
    let runID = try env.runningBoundRun()
    let target = try resultTarget(env: env, runID: runID, nonce: "outbox-abort")
    try env.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER fail_result_outbox BEFORE INSERT ON outbound_deliveries
          BEGIN SELECT RAISE(ABORT, 'outbox abort'); END
          """
      )
    }

    // when / then — a target may never survive without the keyboard-carrying delivery
    #expect(throws: StoreError.self) {
      _ = try env.runs.commitAssistantTurn(
        assistantTurn(env: env, runID: runID, target: target),
        now: env.now
      )
    }
    #expect(try runState(env, runID: runID) == .running)
    #expect(try rowCount(env, table: "feedback_targets") == 0)
    #expect(try rowCount(env, table: "messages", where: "role = 'assistant'") == 0)
  }
}

// MARK: - Fixtures

private extension ResultFeedbackCommitTests {
  static let keyboard = "result-feedback-keyboard"

  func resultTarget(
    env: BoundRunEnvironment,
    runID: Int64,
    nonce: String
  ) throws -> NewFeedbackTarget {
    let binding = try #require(try env.learning.binding(runID: runID))
    return NewFeedbackTarget(
      nonce: nonce,
      jobID: binding.jobID,
      epoch: binding.epoch,
      subjectKind: .run,
      subjectDigest: String(runID),
      allowedActions: [.resultUseful, .resultNotUseful, .resultCorrection],
      ownerUserID: 777,
      chatID: 777,
      expiresAt: binding.occurrenceAt.addingTimeInterval(EvidenceWindow.maximumAge)
    )
  }

  func assistantTurn(
    env: BoundRunEnvironment,
    runID: Int64,
    target: NewFeedbackTarget
  ) -> AssistantTurn {
    AssistantTurn(
      runID: runID,
      sessionID: env.sessionID,
      chatID: 777,
      content: "answer",
      usage: makeProviderUsage(runID: runID, sessionID: env.sessionID),
      chunks: [
        OutboxChunk(stepIndex: 0, chatID: 777, payload: "first", payloadHash: "h0"),
        OutboxChunk(
          stepIndex: 1,
          chatID: 777,
          payload: "answer",
          payloadHash: "h1",
          replyMarkup: Self.keyboard
        ),
      ],
      feedbackTarget: target,
      journalCapture: nil
    )
  }

  func runState(_ env: BoundRunEnvironment, runID: Int64) throws -> RunState? {
    try env.queue.read { db in
      let raw = try String.fetchOne(
        db,
        sql: "SELECT state FROM runs WHERE id = ?",
        arguments: [runID]
      )
      return raw.flatMap(RunState.init(rawValue:))
    }
  }

  func rowCount(
    _ env: BoundRunEnvironment,
    table: String,
    where predicate: String = "1 = 1"
  ) throws -> Int {
    try env.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table) WHERE \(predicate)") ?? -1
    }
  }
}
