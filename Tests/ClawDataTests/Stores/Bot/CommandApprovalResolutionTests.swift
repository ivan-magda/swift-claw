import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct CommandApprovalResolutionTests {
  private struct Fixture {
    let queue: DatabaseQueue

    let commands: CommandStoreGRDB
    let approvals: ApprovalStoreGRDB

    let runID: Int64
    let approvalID: Int64
  }

  /// One session, one run parked at AWAITING_APPROVAL through the real reducer, and one PENDING
  /// approval inserted through the store's own seam — the exact shape `/stop`//`new` must resolve.
  private func makeParkedFixture() throws -> Fixture {
    let queue = try TestDatabase.make()
    let sessions = SessionMessageStoreGRDB(writer: queue)
    let claim = try sessions.claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: SessionKey.telegramDM(chatID: 7),
        chatID: 7,
        userID: 7,
        text: "write the plan",
        isEdited: false,
        journalAdmission: nil,
        ts: Date()
      )
    )
    let sessionID = try #require(claim.sessionID)
    let runID = try #require(claim.runID)
    let runs = RunStoreGRDB(writer: queue)
    _ = try #require(try runs.pickUp(runID: runID, now: Date()))

    let now = Date()
    let approvalID = try queue.write { db -> Int64 in
      _ = try RunStoreGRDB.transitionRun(
        db,
        runID: runID,
        event: .suspendForApproval,
        now: now,
        terminal: nil
      )
      let canonicalArgs = #"{"path":"/w/plan.md"}"#
      return try ApprovalStoreGRDB.insertApproval(
        db,
        NewApproval(
          runID: runID,
          sessionID: sessionID,
          tool: "file_write",
          canonicalArgsJSON: canonicalArgs,
          canonicalTarget: "/w/plan.md",
          argsHash: ApprovalArgsHash.sha256Hex(canonicalArgs),
          policyVersion: "pv16",
          ownerUserID: 7,
          nonce: "nonce-a",
          observationMessageID: 1,
          toolCallID: "c1",
          reason: .askTier,
          createdTs: now,
          expiresTs: now.addingTimeInterval(3600)
        )
      )
    }

    return Fixture(
      queue: queue,
      commands: CommandStoreGRDB(writer: queue),
      approvals: ApprovalStoreGRDB(writer: queue),
      runID: runID,
      approvalID: approvalID
    )
  }

  @Test
  func draftStopCancelsOnlyTheNamedLiveRun() throws {
    // given
    let env = try makeParkedFixture()
    let queued = try SessionMessageStoreGRDB(writer: env.queue).claimAndPersistInbound(
      InboundMessage(
        updateID: 2,
        sessionKey: SessionKey.telegramDM(chatID: 7),
        chatID: 7,
        userID: 7,
        text: "queued",
        isEdited: false,
        journalAdmission: nil,
        ts: Date()
      )
    )
    let queuedID = try #require(queued.runID)

    // when
    let result = try env.commands.applyDraftStop(updateID: 3, runID: env.runID, now: Date())
    let duplicate = try env.commands.applyDraftStop(updateID: 3, runID: queuedID, now: Date())
    let late = try env.commands.applyDraftStop(updateID: 4, runID: env.runID, now: Date())

    // then
    #expect(result.newlyClaimed)
    #expect(result.sessionID == queued.sessionID)
    #expect(result.cancelledRunIDs == [env.runID])
    #expect(result.resolvedApprovalIDs == [env.approvalID])
    #expect(!duplicate.newlyClaimed)
    #expect(late.newlyClaimed && late.cancelledRunIDs.isEmpty)
    #expect(try env.approvals.approval(id: env.approvalID)?.state == .rejected)
    try env.queue.read { db in
      #expect(try RunStoreGRDB.currentRunState(db, runID: env.runID) == .cancelled)
      #expect(try RunStoreGRDB.currentRunState(db, runID: queuedID) == .pending)
      let rows = try Row.fetchAll(
        db,
        sql: "SELECT * FROM audit_events WHERE action = ?",
        arguments: [AuditAction.turnCancelled.rawValue]
      )
      let audit = try #require(rows.first)
      #expect(rows.count == 1)
      #expect(audit["actor"] as String == AuditActor.owner.rawValue)
      #expect(audit["decision"] as String == ApprovalDecision.cancelled.rawValue)
      #expect(audit["run_id"] as Int64 == env.runID)
      #expect(audit["session_id"] as Int64? == result.sessionID)
      #expect(audit["args_redacted"] as String == CommandStoreGRDB.draftStopAuditSource)
    }
  }
}
