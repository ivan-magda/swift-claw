import ClawAgent
import ClawCore
import ClawData
import ClawTestSupport
import Testing

@testable import ClawGateway

/// Holds every turn it starts until the test opens `released`, so the poller's cursor advance is
/// observable while the turn is still in flight.
private struct BlockingTurnRunner: TurnDispatching {
  let started = AsyncGate()
  let released = AsyncGate()

  func run(runID: Int64, sessionID: Int64, chatID: Int64, triggerMessageID: Int64) async throws {
    started.open()
    await released.wait()
  }
}

@Suite
struct TelegramPollerServiceTests {
  private struct Stack {
    let poller: TelegramPollerService
    let transport: RecordingTransport
    let cursor: UpdateCursorStoreGRDB
  }

  private func makeStack(
    batches: [[RawUpdate]],
    allowed: [Int64],
    sendError: TelegramError? = nil,
    dispatcher: any TurnDispatching = FakeTurnRunner()
  ) throws -> Stack {
    let queue = try TestDatabase.make()

    let allowlist = AllowlistStoreGRDB(writer: queue)
    try allowlist.seedAllowlist(userIDs: allowed)

    let transport = RecordingTransport(batches: batches, sendError: sendError)
    let router = MessageRouter(
      processed: ProcessedUpdateStoreGRDB(writer: queue),
      sessionMessages: SessionMessageStoreGRDB(writer: queue),
      commands: CommandStoreGRDB(writer: queue),
      memory: MemoryStoreGRDB(writer: queue),
      memoryCommands: MemoryCommandStoreGRDB(writer: queue),
      pendingConfirmations: PendingConfirmationRegistry(),
      botIdentity: BotIdentity(id: 900, username: "claw_bot"),
      accessControl: AccessControl(allowlist: allowlist, groupChats: []),
      delivery: transport,
      turnRunner: dispatcher,
      imageCache: ImageCache(),
      lanes: SessionLaneRegistry(),
      schedule: makeIdleScheduleSurface(writer: queue),
      coordinator: ApprovalCoordinator(),
      journalCapture: nil,
      notifyJournal: {},
      journal: nil,
      doctor: StubDoctorReporter(),
      logger: TestLog.silent
    )
    let cursor = UpdateCursorStoreGRDB(writer: queue)

    let poller = TelegramPollerService(
      intake: transport,
      router: router,
      cursor: cursor,
      pollTimeout: 0,
      logger: TestLog.silent,
      clock: ScriptedClock { _ in }
    )

    return Stack(poller: poller, transport: transport, cursor: cursor)
  }

  @Test
  func cursorAdvancesAfterEnqueueWithoutWaitingForTurnCompletion() async throws {
    // given
    let runner = BlockingTurnRunner()
    let stack = try makeStack(
      batches: [[textUpdate(id: 100, from: 42, text: "hi")]],
      allowed: [42],
      dispatcher: runner
    )

    // when
    let task = Task {
      try await stack.poller.run()
    }
    let started = await runner.started.waitUntilOpen()
    let polledAgain = await stack.transport.nextPoll.waitUntilOpen()
    runner.released.open()
    task.cancel()
    try await task.value

    // then
    try #require(started && polledAgain)
    #expect(try stack.cursor.loadCursor() == 100)
    #expect(await stack.transport.lastOffset == 101)
    let updates = await stack.transport.lastAllowedUpdates
    #expect(
      Set(updates).isSuperset(of: [
        "message",
        "edited_message",
        "callback_query",
        "my_chat_member",
        "stopped_message_generation",
      ])
    )
  }

  @Test
  func poisonUpdateAdvancesCursorPastIt() async throws {
    // given — an update with no actionable content normalizes to nil → no reply, cursor advances
    let empty = RawUpdate(updateID: 200, message: nil, editedMessage: nil)
    let stack = try makeStack(batches: [[empty]], allowed: [42])

    // when — a second poll only happens after the batch (incl. the synchronous advance) is done
    let task = Task {
      try await stack.poller.run()
    }
    let polledAgain = await stack.transport.nextPoll.waitUntilOpen()
    task.cancel()
    try await task.value

    // then
    try #require(polledAgain)
    #expect(try stack.cursor.loadCursor() == 200)
  }

  @Test
  func transientSendFailureDoesNotAdvanceCursor() async throws {
    // given — a transient send failure must not advance the offset, else the update is acked
    // to Telegram and the reply is silently lost. An unauthorized sender takes the canned-reply
    // path, whose direct send is what fails here (the turn path has no direct send to fail).
    let stack = try makeStack(
      batches: [[textUpdate(id: 100, from: 7, text: "hi")]],
      allowed: [42],
      sendError: .transport("network down")
    )

    // when
    let task = Task {
      try await stack.poller.run()
    }
    let polledAgain = await stack.transport.nextPoll.waitUntilOpen()
    task.cancel()
    try await task.value

    // then
    try #require(polledAgain)
    #expect(await stack.transport.sendAttempts == 1)
    #expect(await stack.transport.lastOffset == nil)
    #expect(try stack.cursor.loadCursor() == nil)
  }
}
