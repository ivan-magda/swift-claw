import ClawAgent
import ClawCore
import ClawGateway
import ClawTestSupport
import Foundation
import GRDB
import Testing

// `@testable` is required for the seed helper: `ApprovalStoreGRDB.insertApproval` (Task 06) is an
// internal db-scoped static, not `public`, so a plain `import ClawData` can't reach it.
@testable import ClawData

// The time limit converts a rendezvous regression (a park that never happens) into a bounded
// failure — the spy's continuation waits would otherwise hang the whole test run silently.
@Suite(.timeLimit(.minutes(1)))
struct ApprovalBootReconcilerTests {
  /// Records every `park` and models the real waiter: it registers with the coordinator and awaits
  /// resolution, so the lane stays held until the row resolves. All rendezvous are continuation-based
  /// (never a sleep or a spin) so the suite is deterministic at nproc=1.
  private actor ParkingSpy: ApprovalParking {
    struct Call: Sendable, Equatable {
      let approvalID: Int64
      let runID: Int64
      let sessionID: Int64
      let chatID: Int64
      let revalidate: Bool
    }

    private let coordinator: ApprovalCoordinator

    private var bufferedCalls: [Call] = []
    private var callWaiters: [CheckedContinuation<Call, Never>] = []

    private var resolvedSignals: [Int64: ApprovalSignal] = [:]
    private var resolutionWaiters: [Int64: [CheckedContinuation<ApprovalSignal, Never>]] = [:]

    init(coordinator: ApprovalCoordinator) {
      self.coordinator = coordinator
    }

    func park(
      approvalID: Int64,
      runID: Int64,
      sessionID: Int64,
      chatID: Int64,
      revalidatePolicyOnApprove: Bool
    ) async {
      let call = Call(
        approvalID: approvalID,
        runID: runID,
        sessionID: sessionID,
        chatID: chatID,
        revalidate: revalidatePolicyOnApprove
      )
      deliver(call)
      // `awaitResolution` returns nil only on cancellation (never in these tests); guard mirrors the
      // real `ApprovalWaiter.park`, which exits cleanly on a nil resolution.
      guard let signal = await coordinator.awaitResolution(approvalID: approvalID) else {
        return
      }
      recordResolution(signal, for: approvalID)
    }

    /// Suspends until the next `park` lands — the deterministic "the boot-parked waiter registered
    /// and is holding the lane" checkpoint the tests synchronize on.
    func nextParkCall() async -> Call {
      if !bufferedCalls.isEmpty {
        return bufferedCalls.removeFirst()
      }
      return await withCheckedContinuation { continuation in
        callWaiters.append(continuation)
      }
    }

    /// Suspends until the parked waiter for `approvalID` observes its coordinator resolution.
    func awaitParkResolution(of approvalID: Int64) async -> ApprovalSignal {
      if let signal = resolvedSignals[approvalID] {
        return signal
      }
      return await withCheckedContinuation { continuation in
        resolutionWaiters[approvalID, default: []].append(continuation)
      }
    }

    private(set) var parkCallCount = 0

    private func deliver(_ call: Call) {
      parkCallCount += 1
      if callWaiters.isEmpty {
        bufferedCalls.append(call)
      } else {
        callWaiters.removeFirst().resume(returning: call)
      }
    }

    private func recordResolution(_ signal: ApprovalSignal, for approvalID: Int64) {
      resolvedSignals[approvalID] = signal
      let waiters = resolutionWaiters[approvalID] ?? []
      resolutionWaiters[approvalID] = nil
      for waiter in waiters {
        waiter.resume(returning: signal)
      }
    }
  }

  private struct Fixture {
    let queue: DatabaseQueue
    let store: ApprovalStoreGRDB

    let lanes: SessionLaneRegistry
    let coordinator: ApprovalCoordinator

    let spy: ParkingSpy

    func reconciler(now instant: Date) -> ApprovalBootReconciler {
      ApprovalBootReconciler(
        approvals: store,
        runs: RunStoreGRDB(writer: queue),
        lanes: lanes,
        coordinator: coordinator,
        waiter: spy,
        now: {
          instant
        },
        logger: TestLog.silent
      )
    }

    func seedRun(state: String) throws -> Int64 {
      try queue.write { db in
        try db.execute(
          sql: "INSERT INTO runs(session_id, state, created_ts, updated_ts) VALUES (1, ?, ?, ?)",
          arguments: [state, Date(), Date()]
        )
        return db.lastInsertedRowID
      }
    }

    @discardableResult
    func insertApproval(
      runID: Int64,
      nonce: String,
      createdTs: Date,
      expiresTs: Date
    ) throws -> Int64 {
      let canonicalArgsJSON = #"{"path":"/w/plan.md"}"#
      // Production's suspend commit always inserts the placeholder observation row the approval
      // points back at (§5.3), and `unresolvedAtBoot`'s crash-window arm keys on that placeholder
      // still being unfilled — a dangling observation id would make the row invisible at boot.
      return try queue.write { db in
        try db.execute(
          sql: """
            INSERT INTO messages(session_id, run_id, role, content, provenance, ts, tool_call_id)
            VALUES (1, ?, 'tool', ?, 'untrusted', ?, 'c1')
            """,
          arguments: [runID, RunStoreGRDB.placeholderObservationContent, Date()]
        )
        let observationMessageID = db.lastInsertedRowID
        let newApproval = NewApproval(
          runID: runID,
          sessionID: 1,
          tool: "file_write",
          canonicalArgsJSON: canonicalArgsJSON,
          canonicalTarget: "/w/plan.md",
          argsHash: ApprovalArgsHash.sha256Hex(canonicalArgsJSON),
          policyVersion: "pv16",
          ownerUserID: 7,
          nonce: nonce,
          observationMessageID: observationMessageID,
          toolCallID: "c1",
          reason: .askTier,
          createdTs: createdTs,
          expiresTs: expiresTs
        )
        return try ApprovalStoreGRDB.insertApproval(db, newApproval)
      }
    }

    func approvalState(_ id: Int64) throws -> ApprovalState? {
      try store.approval(id: id)?.state
    }
  }

  private func makeFixture() throws -> Fixture {
    let queue = try TestDatabase.make()
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO sessions(session_key, created_ts, updated_ts, tainted)
          VALUES ('tg:dm:7', ?, ?, 0)
          """,
        arguments: [Date(), Date()]
      )
    }
    let coordinator = ApprovalCoordinator()
    return Fixture(
      queue: queue,
      store: ApprovalStoreGRDB(writer: queue),
      lanes: SessionLaneRegistry(),
      coordinator: coordinator,
      spy: ParkingSpy(coordinator: coordinator)
    )
  }

  @Test
  func approvedClaimedRunIsSettledInPlaceWithoutAPark() async throws {
    // given — the §6.6 claimed crash window after the orphan sweep: the claim committed and the
    // process died before the result record, so boot finds run FAILED + APPROVED row + placeholder
    let env = try makeFixture()
    let claimedRun = try env.seedRun(state: RunState.failed.rawValue)
    let now = Date(timeIntervalSince1970: 1_782_000_000)
    let approvalID = try env.insertApproval(
      runID: claimedRun,
      nonce: "n-claimed",
      createdTs: now,
      expiresTs: now.addingTimeInterval(3600)
    )
    try await env.queue.write { db in
      try db.execute(
        sql: "UPDATE approvals SET state = 'APPROVED' WHERE id = ?",
        arguments: [approvalID]
      )
    }

    // when
    await env.reconciler(now: now).reconcile()

    // then — settled in place, NO waiter park (there is nothing to resume): the placeholder is
    // resolved with the unknown-outcome note and the owner notice is enqueued UNCONDITIONALLY —
    // the run's sent approval prompt suppresses the generic degradation notice, so this is the
    // only signal the owner gets
    #expect(await env.spy.parkCallCount == 0)
    let observation = try await env.queue.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT content FROM messages WHERE run_id = ?",
        arguments: [claimedRun]
      )
    }
    #expect(observation?.contains("restarted") == true)
    let notice = try await env.queue.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT payload FROM outbound_deliveries WHERE run_id = ? AND status = 'PENDING'",
        arguments: [claimedRun]
      )
    }
    #expect(notice?.contains("file_write") == true)
  }

  @Test
  func approvedAwaitingRunReParksUnderCrashWindowRevalidation() async throws {
    // given — the §6.5 crash window: the row was granted, the process died before execution, so boot
    // finds an APPROVED row on an AWAITING_APPROVAL run
    let env = try makeFixture()
    let runID = try env.seedRun(state: RunState.awaitingApproval.rawValue)
    let now = Date(timeIntervalSince1970: 1_782_000_000)
    let approvalID = try env.insertApproval(
      runID: runID,
      nonce: "n-crash",
      createdTs: now,
      expiresTs: now.addingTimeInterval(3600)
    )
    try await env.queue.write { db in
      try db.execute(
        sql: "UPDATE approvals SET state = 'APPROVED' WHERE id = ?",
        arguments: [approvalID]
      )
    }

    // when
    await env.reconciler(now: now).reconcile()
    let call = await env.spy.nextParkCall()

    // then — re-parked with revalidatePolicyOnApprove true and the .approved signal buffered, so the
    // waiter re-validates policy_version before executing (or fails the RUN on mismatch, §6.5). The
    // row STAYS APPROVED — the boot re-validation is the waiter's job, never the reconciler's
    #expect(call.revalidate == true)
    #expect(try env.approvalState(approvalID) == .approved)
    #expect(await env.spy.awaitParkResolution(of: approvalID) == .approved)
  }
}
