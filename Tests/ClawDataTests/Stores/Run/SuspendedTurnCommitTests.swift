import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct SuspendedTurnCommitTests {
  private struct Fixture {
    let queue: DatabaseQueue
    let sessionID: Int64
    let runID: Int64
  }

  private func makeRunningFixture() throws -> Fixture {
    let queue = try TestDatabase.make()
    let sessions = SessionMessageStoreGRDB(writer: queue)
    let claim = try sessions.claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: "tg:dm:7",
        chatID: 7,
        userID: 7,
        text: "write the plan",
        isEdited: false,
        journalAdmission: nil,
        ts: Date()
      )
    )
    let runs = RunStoreGRDB(writer: queue)
    let runID = try #require(claim.runID)
    _ = try #require(try runs.pickUp(runID: runID, now: Date()))
    return Fixture(queue: queue, sessionID: try #require(claim.sessionID), runID: runID)
  }

  private func makeCommit() -> SuspendedTurnCommit {
    let recorded = RecordedToolAction(
      tool: "file_write",
      canonicalArgsJSON: #"{"content":"hi","path":"notes/plan.md"}"#,
      argsHash: "hash16",
      canonicalTarget: "/workspace/notes/plan.md",
      reason: .askTier,
      presentation: ToolApprovalPresentation(
        blastRadius: "create, 2 B",
        contentPreview: "hi",
        warnings: []
      )
    )
    let buttonChunk = OutboxChunk(
      stepIndex: 0,
      chatID: 7,
      payload: "Approve writing /workspace/notes/plan.md?",
      payloadHash: "hash",
      approvalID: nil,
      replyMarkup: #"{"inline_keyboard":[[{"text":"Approve","callback_data":"apr:n0:y"}]]}"#
    )
    return SuspendedTurnCommit(
      assistantContent: "Let me save that.",
      toolCallsJSON: #"[{"id":"w1","name":"file_write","arguments":"{}"}]"#,
      completedObservations: [],
      pending: PendingToolAction(toolCallID: "w1", recorded: recorded),
      ownerUserID: 7,
      nonce: "n0",
      promptChunks: [buttonChunk],
      setTainted: false,
      setPrivateData: true,
      expiresTs: Date().addingTimeInterval(3600)
    )
  }

  private func count(_ queue: DatabaseQueue, _ sql: String) throws -> Int {
    try queue.read { db in
      try Int.fetchOne(db, sql: sql) ?? 0
    }
  }

  @Test
  func aWriteFaultRollsBackTheEntireCheckpoint() throws {
    // given — the fault seam throws just before the commit returns (still inside the txn)
    let fixture = try makeRunningFixture()
    struct InjectedFault: Error {}
    let runs = RunStoreGRDB(
      writer: fixture.queue,
      suspendCommitFault: {
        throw InjectedFault()
      }
    )

    // when / then — the whole checkpoint rolls back (the fault surfaces classified at the seam)
    #expect(throws: StoreError.self) {
      _ = try runs.commitSuspendedTurn(
        runID: fixture.runID,
        sessionID: fixture.sessionID,
        commit: makeCommit(),
        now: Date()
      )
    }

    let runState = try fixture.queue.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT state FROM runs WHERE id = ?",
        arguments: [fixture.runID]
      )
    }
    #expect(runState == RunState.running.rawValue)
    #expect(try count(fixture.queue, "SELECT COUNT(*) FROM approvals") == 0)
    #expect(try count(fixture.queue, "SELECT COUNT(*) FROM messages WHERE role = 'tool'") == 0)
    #expect(
      try count(
        fixture.queue,
        "SELECT COUNT(*) FROM messages WHERE role = 'assistant' AND tool_calls IS NOT NULL"
      ) == 0
    )
    #expect(
      try count(
        fixture.queue,
        "SELECT COUNT(*) FROM audit_events WHERE action = 'approval_requested'"
      ) == 0
    )
    #expect(try count(fixture.queue, "SELECT COUNT(*) FROM outbound_deliveries") == 0)
  }
}

// MARK: - Provider Replay State

extension SuspendedTurnCommitTests {
  /// Deliberately not valid UTF-8: a seam that stringified the blob would mangle it rather than
  /// round-trip it.
  static let anchorState = ProviderExchangeState(
    issuer: "openai-chatgpt-responses-v1:suspend",
    payload: Data([0x00, 0xC3, 0x28, 0xFF])
  )

  // The lossy conversion is the point here: the failable initializer the rule prefers returns nil
  // for these bytes, which would assert nothing at all.
  // swiftlint:disable optional_data_string_conversion

  /// The payload as a leak would actually expose it. Searching audit or prompt text for the raw
  /// bytes can never fail — a `String`'s UTF-8 view cannot emit `0xFF` — so non-exposure is
  /// asserted against the lossy form a stringifying seam really produces.
  static let anchorPayloadAsLossyText = String(decoding: anchorState.payload, as: UTF8.self)

  // swiftlint:enable optional_data_string_conversion

  private func statefulCommit() -> SuspendedTurnCommit {
    let base = makeCommit()
    return SuspendedTurnCommit(
      assistantContent: base.assistantContent,
      toolCallsJSON: base.toolCallsJSON,
      completedObservations: [ToolObservationRow(toolCallID: "w0", content: "already ran")],
      pending: base.pending,
      ownerUserID: base.ownerUserID,
      nonce: base.nonce,
      promptChunks: base.promptChunks,
      setTainted: base.setTainted,
      setPrivateData: base.setPrivateData,
      providerState: Self.anchorState,
      expiresTs: base.expiresTs
    )
  }

  @Test
  func providerStateNeverReachesTheAuditTrailOrTheApprovalPrompt() throws {
    // given — the suspend commit is the one store path that writes an audit row and an owner-facing
    // prompt in the same transaction as an anchor's state
    let fixture = try makeRunningFixture()
    let runs = RunStoreGRDB(writer: fixture.queue)

    // when
    _ = try runs.commitSuspendedTurn(
      runID: fixture.runID,
      sessionID: fixture.sessionID,
      commit: statefulCommit(),
      now: Date()
    )

    // then — both surfaces exist and neither holds the issuer or the payload
    let auditRows = try fixture.queue.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM audit_events").map { row in
        "\(row)"
      }
    }
    let prompts = try fixture.queue.read { db in
      try String.fetchAll(db, sql: "SELECT payload FROM outbound_deliveries")
    }
    #expect(auditRows.isEmpty == false)
    #expect(prompts.isEmpty == false)
    for text in auditRows + prompts {
      #expect(text.contains(Self.anchorState.issuer) == false)
      #expect(text.contains(Self.anchorPayloadAsLossyText) == false)
    }
  }
}
