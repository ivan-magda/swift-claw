import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

@Suite
struct ApprovedActionExecutorTests {
  /// Records whether a tool double's `execute` ever ran — the cancel-race tests assert a claimed
  /// terminal run means the external effect NEVER starts.
  private actor ExecutionProbe {
    private(set) var executed = false

    func mark() {
      executed = true
    }
  }

  private struct RecordingWriteTool: Tool {
    let toolName: String
    let payload: ToolPayload
    let started: AsyncGate?
    let release: AsyncGate?
    let probe: ExecutionProbe?

    init(
      toolName: String,
      result: String,
      status: ToolObservationStatus = .ok,
      ingestedUntrusted: Bool = false,
      readPrivateData: Bool = false,
      started: AsyncGate? = nil,
      release: AsyncGate? = nil,
      probe: ExecutionProbe? = nil
    ) {
      self.toolName = toolName
      payload = ToolPayload(
        content: result,
        status: status,
        ingestedUntrusted: ingestedUntrusted,
        readPrivateData: readPrivateData
      )
      self.started = started
      self.release = release
      self.probe = probe
    }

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
      .milliseconds(1)
    }

    func canonicalTarget(arguments: JSONValue) -> CanonicalTargetResolution? {
      nil
    }

    func execute(arguments: JSONValue, canonicalTarget: String?) async -> ToolPayload {
      await probe?.mark()
      started?.open()
      await release?.waitIgnoringCancellation()
      return payload
    }
  }

  /// Reports the run's LIVE state as its result, so a test can pin down what the run row said at
  /// the moment the tool body ran.
  private struct RunStateReportingTool: Tool {
    let queue: DatabaseQueue
    let runID: Int64

    var definition: ToolDefinition {
      ToolDefinition(
        name: "file_write",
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
      let state =
        (try? await queue.read { db in
          try String.fetchOne(db, sql: "SELECT state FROM runs WHERE id = ?", arguments: [runID])
        }) ?? "unreadable"
      return ToolPayload(content: state, status: .ok, ingestedUntrusted: false)
    }
  }

  struct Fixture {
    let queue: DatabaseQueue
    let runs: RunStoreGRDB
    let sessionID: Int64
    let runID: Int64
    let observationMessageID: Int64
  }

  func makeSuspendedFixture() throws -> Fixture {
    let queue = try TestDatabase.make()
    let sessions = SessionMessageStoreGRDB(writer: queue)
    let sessionKey = SessionKey.telegramDM(chatID: 7)
    let claim = try sessions.claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: sessionKey,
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
      return messageID
    }
    return Fixture(
      queue: queue,
      runs: runs,
      sessionID: sessionID,
      runID: runID,
      observationMessageID: observationMessageID
    )
  }

  func approval(
    _ env: Fixture,
    tool: String,
    argsJSON: String,
    target: String = "/w/plan.md",
    reason: ApprovalReason = .askTier
  ) -> Approval {
    Approval(
      id: 1,
      runID: env.runID,
      sessionID: env.sessionID,
      state: .approved,
      tool: tool,
      canonicalArgsJSON: argsJSON,
      canonicalTarget: target,
      argsHash: ApprovalArgsHash.sha256Hex(argsJSON),
      policyVersion: "pv",
      ownerUserID: 7,
      nonce: "nonce-a",
      observationMessageID: env.observationMessageID,
      toolCallID: "c1",
      reason: reason,
      promptMessageID: 900,
      createdTs: Date(),
      expiresTs: Date(),
      resolvedTs: Date()
    )
  }

  func makeExecutor(
    _ env: Fixture,
    tools: [any Tool],
    runs: (any RunStore)? = nil,
    redactArguments: @escaping @Sendable (_ text: String) -> String = {
      $0
    }
  ) -> ApprovedActionExecutor {
    ApprovedActionExecutor(
      tools: Dictionary(
        uniqueKeysWithValues: tools.map {
          ($0.definition.name, $0)
        }
      ),
      runs: runs ?? env.runs,
      redactArguments: redactArguments,
      now: {
        Date()
      },
      logger: TestLog.silent
    )
  }

  private func messageContent(_ env: Fixture) throws -> String? {
    try env.queue.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT content FROM messages WHERE id = ?",
        arguments: [env.observationMessageID]
      )
    }
  }

  private func runState(_ env: Fixture) throws -> String? {
    try env.queue.read { db in
      try String.fetchOne(db, sql: "SELECT state FROM runs WHERE id = ?", arguments: [env.runID])
    }
  }

  private func lastToolAudit(_ env: Fixture) throws -> Row {
    try env.queue.read { db in
      try #require(
        try Row.fetchOne(
          db,
          sql: """
            SELECT tool, args_redacted, result_size, decision
            FROM audit_events
            WHERE run_id = ? AND action = ?
            ORDER BY id DESC LIMIT 1
            """,
          arguments: [env.runID, AuditAction.toolCall.rawValue]
        )
      )
    }
  }

  @Test
  func corruptPersistedOriginRefusesBeforeExternalExecution() async throws {
    // given
    let env = try makeSuspendedFixture()
    let probe = ExecutionProbe()
    let tool = RecordingWriteTool(toolName: "file_write", result: "written", probe: probe)
    let executor = makeExecutor(env, tools: [tool])
    try await env.queue.write { database in
      try database.execute(
        sql: "UPDATE runs SET origin = ? WHERE id = ?",
        arguments: ["unrecognized-origin", env.runID]
      )
    }

    // when
    let outcome = await executor.executeApproved(
      approval(env, tool: tool.definition.name, argsJSON: "{}")
    )

    // then
    #expect(outcome == .committed)
    #expect(await probe.executed == false)
    let status: String = try lastToolAudit(env)["decision"]
    #expect(status == ToolObservationStatus.error.rawValue)
  }

  @Test
  func aRunCancelledAfterApprovalNeverExecutesTheWrite() async throws {
    // given — the Approve callback won its CAS, then /stop drove the run terminal before the
    // waiter reached the executor (the §6.6 cancel race)
    let env = try makeSuspendedFixture()
    try await env.queue.write { db in
      _ = try RunStoreGRDB.transitionRun(
        db,
        runID: env.runID,
        event: .cancel,
        now: Date(),
        terminal: .deferred(.ownerCancelled)
      )
    }
    let probe = ExecutionProbe()
    let executor = makeExecutor(
      env,
      tools: [RecordingWriteTool(toolName: "file_write", result: "MUST NOT LAND", probe: probe)]
    )

    // when
    let commit = await executor.executeApproved(
      approval(env, tool: "file_write", argsJSON: #"{"path":"plan.md"}"#)
    )

    // then — the tool body never ran, the run stays cancelled, and the placeholder is resolved
    // with the truthful not-run note instead of dangling
    #expect(commit == .runNotResumable)
    #expect(await probe.executed == false)
    #expect(try runState(env) == RunState.cancelled.rawValue)
    #expect(try messageContent(env) == ApprovedActionExecutor.notResumableObservationContent)
  }

  @Test
  func theRunIsClaimedRunningBeforeTheToolBodyExecutes() async throws {
    // given — a tool that reports the run row's live state from inside its own body
    let env = try makeSuspendedFixture()
    let executor = makeExecutor(
      env,
      tools: [RunStateReportingTool(queue: env.queue, runID: env.runID)]
    )

    // when
    let commit = await executor.executeApproved(
      approval(env, tool: "file_write", argsJSON: #"{"path":"plan.md"}"#)
    )

    // then — the AWAITING→RUNNING claim committed BEFORE the external effect started, so a /stop
    // arriving from here on can only cancel a run that already owns its write
    #expect(commit == .committed)
    #expect(try messageContent(env) == RunState.running.rawValue)
  }
}
