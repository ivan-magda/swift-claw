import ClawAgent
import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

@Suite
struct ApprovalWaiterTests {
  // MARK: - Doubles

  /// A `Tool` double the executor runs on the approve path.
  private struct StubTool: Tool {
    let toolName: String
    let result: String

    var definition: ToolDefinition {
      ToolDefinition(
        name: toolName,
        description: "stub",
        parameters: .object(["type": .string("object")]),
        metadataProvenance: .trusted,
        egressClass: .none,
        riskLevel: .ask
      )
    }

    var timeout: Duration {
      .seconds(1)
    }

    func canonicalTarget(arguments: JSONValue) -> CanonicalTargetResolution? {
      nil
    }

    func execute(arguments: JSONValue, canonicalTarget: String?) async -> ToolPayload {
      ToolPayload(content: result, status: .ok, ingestedUntrusted: false)
    }
  }

  /// Scripts the executor seam directly: the commit outcome the waiter must branch on.
  private struct ScriptedExecutor: ApprovedActionExecuting {
    let commit: ApprovedCommitOutcome

    func executeApproved(_ approval: Approval) async -> ApprovedCommitOutcome {
      commit
    }
  }

  /// Records `resume` calls; `run` is unused on the waiter path.
  private actor ResumeRecorder: TurnDispatching {
    struct ResumeCall: Sendable, Equatable {
      let runID: Int64
      let contextBoundMessageID: Int64
    }

    private(set) var resumeCalls: [ResumeCall] = []

    func run(runID: Int64, sessionID: Int64, chatID: Int64, triggerMessageID: Int64) async throws {}

    func resume(runID: Int64, sessionID: Int64, chatID: Int64, contextBoundMessageID: Int64) async {
      resumeCalls.append(ResumeCall(runID: runID, contextBoundMessageID: contextBoundMessageID))
    }
  }

  private actor RecordingDelivery: MessageDelivery {
    private(set) var texts: [String] = []

    func sendMessage(
      to target: DeliveryTarget,
      text: String,
      replyMarkup: String?
    ) async throws -> Int64 {
      texts.append(text)
      return 1
    }

    func sendRichMessage(
      to target: DeliveryTarget,
      markdown: String,
      replyMarkup: String?
    ) async throws -> Int64 {
      1
    }
  }

  private actor RecordingCallbacks: CallbackResponding {
    private(set) var disarmed: [Int64] = []

    func answerCallbackQuery(id: String, text: String?) async throws {}

    func editMessageReplyMarkup(
      chatID: Int64,
      messageID: Int64,
      replyMarkup: String?
    ) async throws {
      if replyMarkup == nil {
        disarmed.append(messageID)
      }
    }
  }

  // MARK: - Fixture

  private struct Fixture {
    let queue: DatabaseQueue
    let runs: RunStoreGRDB
    let approvals: ApprovalStoreGRDB

    let sessionID: Int64
    let runID: Int64
    let approvalID: Int64
    let observationMessageID: Int64
    let promptMessageID: Int64
  }

  /// A suspended run with a placeholder observation and an APPROVED approvals row (seeded raw so
  /// the test does not depend on the Task-06 CAS internals; the waiter reads it via the real store).
  private func makeApprovedFixture(policyVersion: String = "pv") throws -> Fixture {
    let queue = try TestDatabase.make()
    let sessions = SessionMessageStoreGRDB(writer: queue)
    let claim = try sessions.claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: SessionKey.telegramDM(chatID: 7),
        chatID: 7,
        userID: 7,
        text: "write",
        isEdited: false,
        journalAdmission: nil,
        ts: Date()
      )
    )
    let sessionID = try #require(claim.sessionID)
    let runID = try #require(claim.runID)
    let runs = RunStoreGRDB(writer: queue)
    _ = try #require(try runs.pickUp(runID: runID, now: Date()))

    let promptMessageID: Int64 = 900
    let argsJSON = #"{"path":"plan.md"}"#
    let observationMessageID = try queue.write { db -> Int64 in
      try db.execute(
        sql: """
          INSERT INTO messages(session_id, run_id, role, content, provenance, ts, tool_call_id)
          VALUES (?, ?, 'tool', 'awaiting owner approval', 'untrusted', ?, 'c1')
          """,
        arguments: [sessionID, runID, Date()]
      )
      let messageID = db.lastInsertedRowID
      _ = try RunStoreGRDB.transitionRun(
        db,
        runID: runID,
        event: .suspendForApproval,
        now: Date(),
        terminal: nil
      )
      try db.execute(
        sql: """
          INSERT INTO approvals(run_id, session_id, state, tool, canonical_args, canonical_target,
            args_hash, policy_version, owner_user_id, nonce, observation_message_id, tool_call_id,
            reason, prompt_message_id, created_ts, expires_ts)
          VALUES (?, ?, 'APPROVED', 'file_write', ?, '/w/plan.md', ?, ?, 7, 'nonce-a', ?, 'c1',
            'ask_tier', ?, 1782000000, 1782003600)
          """,
        arguments: [
          runID,
          sessionID,
          argsJSON,
          ApprovalArgsHash.sha256Hex(argsJSON),
          policyVersion,
          messageID,
          promptMessageID,
        ]
      )
      return messageID
    }
    let approvalID = try queue.read { db in
      try #require(try Int64.fetchOne(db, sql: "SELECT id FROM approvals WHERE nonce = 'nonce-a'"))
    }

    return Fixture(
      queue: queue,
      runs: runs,
      approvals: ApprovalStoreGRDB(writer: queue),
      sessionID: sessionID,
      runID: runID,
      approvalID: approvalID,
      observationMessageID: observationMessageID,
      promptMessageID: promptMessageID
    )
  }

  private func makeWaiter(
    _ env: Fixture,
    coordinator: ApprovalCoordinator,
    turns: ResumeRecorder,
    delivery: RecordingDelivery,
    callbacks: RecordingCallbacks,
    currentPolicyVersion: @escaping @Sendable () throws -> String = {
      "pv"
    },
    executor: (any ApprovedActionExecuting)? = nil,
    typing: any TypingIndicator = NoopTyping(),
    clock: any Clock<Duration> = ContinuousClock()
  ) -> ApprovalWaiter {
    ApprovalWaiter(
      approvals: env.approvals,
      runs: env.runs,
      coordinator: coordinator,
      executor: executor
        ?? ApprovedActionExecutor(
          tools: ["file_write": StubTool(toolName: "file_write", result: "Wrote 12 B.")],
          runs: env.runs,
          redactArguments: {
            $0
          },
          now: {
            Date()
          },
          logger: TestLog.silent
        ),
      turns: turns,
      delivery: delivery,
      callbacks: callbacks,
      typing: typing,
      clock: clock,
      currentPolicyVersion: currentPolicyVersion,
      now: {
        Date()
      },
      logger: TestLog.silent
    )
  }

  private func runState(_ env: Fixture) throws -> String? {
    try env.queue.read { db in
      try String.fetchOne(db, sql: "SELECT state FROM runs WHERE id = ?", arguments: [env.runID])
    }
  }

  private func approvalState(_ env: Fixture) throws -> String? {
    try env.queue.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT state FROM approvals WHERE id = ?",
        arguments: [env.approvalID]
      )
    }
  }

  @Test
  func aRecordFailedOutcomeTellsTheOwnerTheActionRan() async throws {
    // given — the tool executed but recording its result threw; the copy must NOT promise a retry
    let env = try makeApprovedFixture()
    let coordinator = ApprovalCoordinator()
    let turns = ResumeRecorder()
    let delivery = RecordingDelivery()
    let callbacks = RecordingCallbacks()
    let waiter = makeWaiter(
      env,
      coordinator: coordinator,
      turns: turns,
      delivery: delivery,
      callbacks: callbacks,
      executor: ScriptedExecutor(commit: .recordFailed)
    )

    // when
    await coordinator.signal(.approved, forApprovalID: env.approvalID)
    await waiter.park(
      approvalID: env.approvalID,
      runID: env.runID,
      sessionID: env.sessionID,
      chatID: 7,
      revalidatePolicyOnApprove: false
    )

    // then
    #expect(await turns.resumeCalls.isEmpty)
    #expect(
      await delivery.texts == [
        "The approved action ran, but I couldn't record its result; a restart will settle things.",
      ]
    )
    #expect(await callbacks.disarmed == [env.promptMessageID])
  }

  @Test
  func bootRevalidationOnPolicyMismatchFailsTheRunAndLeavesTheRowApproved() async throws {
    // given — the recorded policy_version no longer matches the current one (§6.5 crash window)
    let env = try makeApprovedFixture(policyVersion: "pv-old")
    let coordinator = ApprovalCoordinator()
    let turns = ResumeRecorder()
    let delivery = RecordingDelivery()
    let callbacks = RecordingCallbacks()
    let waiter = makeWaiter(
      env,
      coordinator: coordinator,
      turns: turns,
      delivery: delivery,
      callbacks: callbacks,
      currentPolicyVersion: {
        "pv-new"
      }
    )

    // when
    await coordinator.signal(.approved, forApprovalID: env.approvalID)
    await waiter.park(
      approvalID: env.approvalID,
      runID: env.runID,
      sessionID: env.sessionID,
      chatID: 7,
      revalidatePolicyOnApprove: true
    )

    // then — the RUN fails, the row stays APPROVED (the one granted-then-denied pair), no resume,
    // the owner gets a plain-language notice, and the placeholder observation is RESOLVED — left
    // dangling it would assert a pending approval to every later turn and false-trigger the boot
    // claimed-window settlement on the next restart
    #expect(try runState(env) == RunState.failed.rawValue)
    #expect(try approvalState(env) == ApprovalState.approved.rawValue)
    #expect(await turns.resumeCalls.isEmpty)
    #expect(await delivery.texts.isEmpty == false)
    let observation = try await env.queue.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT content FROM messages WHERE id = ?",
        arguments: [env.observationMessageID]
      )
    }
    #expect(observation == ApprovalWaiter.deniedObservationContent(for: .stalePolicy))
    let auditDecision = try await env.queue.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT decision FROM audit_events WHERE action = ? AND run_id = ?",
        arguments: [AuditAction.approvalDenied.rawValue, env.runID]
      )
    }
    #expect(auditDecision == ApprovalDecision.stalePolicy.rawValue)
  }
}
