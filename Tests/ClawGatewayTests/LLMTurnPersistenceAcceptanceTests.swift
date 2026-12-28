// swiftlint:disable function_body_length
import ClawAgent
import ClawCore
import ClawData
import ClawTelegram
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

// MARK: - Test doubles

/// The real `AgentRuntime` calls this; it records the assembled message count (so the multi-turn
/// test can assert history was threaded in) and returns a scripted outcome — a canned answer or a
/// provider error — so each acceptance test drives the turn down a chosen branch.
actor RecordingProvider: LLMProvider {
  enum Outcome: Sendable {
    case respond(String)
    case fail(ProviderError)
  }

  private let outcome: Outcome
  private let blocksFirstCall: Bool
  /// Attached to a successful reply so the persistence path threads it onto the assistant anchor —
  /// the opaque provider replay state whose bytes must never reach FTS, outbox, or audit.
  private let providerState: ProviderExchangeState?

  private(set) var requests: [[ChatMessage]] = []
  private var requestContinuations: [CheckedContinuation<Void, Never>] = []
  private var firstCallRelease: CheckedContinuation<Void, Never>?

  init(
    _ outcome: Outcome,
    blocksFirstCall: Bool = false,
    providerState: ProviderExchangeState? = nil
  ) {
    self.outcome = outcome
    self.blocksFirstCall = blocksFirstCall
    self.providerState = providerState
  }

  func complete(request: ChatRequest) async throws -> ChatResponse {
    requests.append(request.messages)
    for continuation in requestContinuations {
      continuation.resume()
    }
    requestContinuations.removeAll()
    if blocksFirstCall && requests.count == 1 {
      await withCheckedContinuation { continuation in
        firstCallRelease = continuation
      }
    }

    switch outcome {
    case .respond(let answer):
      return ChatResponse(
        content: answer,
        finishReason: "stop",
        usage: ChatUsage(promptTokens: 10, completionTokens: 5, totalTokens: 15),
        costFromProvider: 0.0021,
        providerState: providerState
      )
    case .fail(let error):
      throw error
    }
  }

  func waitForRequestCount(_ count: Int) async {
    while requests.count < count {
      await withCheckedContinuation { continuation in
        requestContinuations.append(continuation)
      }
    }
  }

  func releaseFirstCall() {
    firstCallRelease?.resume()
    firstCallRelease = nil
  }
}

/// Hold a stream open until the first visible draft, then report a possibly billed failure.
private actor StreamingAcceptanceProvider: LLMProvider {
  nonisolated let release = AsyncGate()
  private(set) var completeCalls = 0
  private(set) var streamCalls = 0

  func complete(request: ChatRequest) async throws -> ChatResponse {
    completeCalls += 1
    return okResponse(content: "blocking fallback")
  }

  nonisolated func stream(request: ChatRequest) -> LLMEventStream {
    LLMEventStream.make { sink in
      await self.recordStreamCall()
      try? await sink.sendDelta("stream ")
      await self.release.wait()
      return .failed(
        ProviderFailure(
          cause: .retryable(status: nil, message: "drop"),
          accounting: .mayHaveStarted(observing: 0)
        )
      )
    }
  }

  private func recordStreamCall() {
    streamCalls += 1
  }
}

actor StopNewProvider: LLMProvider {
  private(set) var requests: [[ChatMessage]] = []

  private var requestContinuations: [(count: Int, continuation: CheckedContinuation<Void, Never>)] =
    []

  func complete(request: ChatRequest) async throws -> ChatResponse {
    requests.append(request.messages)
    resumeRequestContinuations()

    if requests.count == 1 {
      await suspendUntilCancelled()
      throw CancellationError()
    }

    return ChatResponse(
      content: "fresh reply",
      finishReason: "stop",
      usage: ChatUsage(promptTokens: 10, completionTokens: 5, totalTokens: 15),
      costFromProvider: 0.0021
    )
  }

  func waitForRequestCount(_ count: Int) async {
    guard requests.count < count else {
      return
    }
    await withCheckedContinuation { continuation in
      requestContinuations.append((count: count, continuation: continuation))
    }
  }

  private func resumeRequestContinuations() {
    let currentCount = requests.count
    let ready = requestContinuations.filter {
      $0.count <= currentCount
    }
    requestContinuations.removeAll {
      $0.count <= currentCount
    }
    for waiter in ready {
      waiter.continuation.resume()
    }
  }
}

// MARK: - Stack

/// The full lane-dispatched wiring over one `DatabaseWriter`: `router.handle` persists and enqueues;
/// the lane commits without sending, then `dispatcher.drainOnce()` delivers PENDING outbox rows.
struct Stack {
  let router: MessageRouter
  let dispatcher: OutboxDispatcher<ContinuousClock>
  let transport: RecordingTransport
  let provider: RecordingProvider
  let signal: OutboxSignal
  let sessionMessages: SessionMessageStoreGRDB
  let cursor: UpdateCursorStoreGRDB
  let chatID: Int64
  let lanes: SessionLaneRegistry
}

struct StopNewStack {
  let router: MessageRouter
  let transport: RecordingTransport
  let provider: StopNewProvider
  let signal: OutboxSignal
  let outbox: OutboxStoreGRDB
  let chatID: Int64
}

private struct StreamingStack {
  let router: MessageRouter
  let transport: RecordingTransport
  let provider: StreamingAcceptanceProvider
  let signal: OutboxSignal
  let chatID: Int64
}

func makeAcceptanceContextBuilder(
  writer: any DatabaseWriter,
  workspace: any WorkspaceReading = EmptyWorkspace()
) -> ContextBuilder {
  ContextBuilder(
    systemPrompt: SystemPrompt.minimal,
    workspace: workspace,
    memoryStore: MemoryStoreGRDB(writer: writer),
    retriever: RetrieverGRDB(writer: writer),
    budget: .default,
    journalFiles: nil,
    journalPolicy: .disabled
  )
}

/// Assembles the production lane stack over `writer`, seeding `chatID` onto the allowlist and
/// scripting the provider with `outcome`.
func makeStack(
  writer: any DatabaseWriter,
  allow chatID: Int64 = 42,
  outcome: RecordingProvider.Outcome,
  blocksFirstProviderCall: Bool = false,
  providerState: ProviderExchangeState? = nil,
  workspace: any WorkspaceReading = EmptyWorkspace(),
  images: (any ImageMessageHandling)? = nil
) throws -> Stack {
  let allowlist = AllowlistStoreGRDB(writer: writer)
  try allowlist.seedAllowlist(userIDs: [chatID])

  let processed = ProcessedUpdateStoreGRDB(writer: writer)
  let cursor = UpdateCursorStoreGRDB(writer: writer)
  let sessionMessages = SessionMessageStoreGRDB(writer: writer)
  let commands = CommandStoreGRDB(writer: writer)
  let runs = RunStoreGRDB(writer: writer)
  let usage = UsageStoreGRDB(writer: writer)
  let outbox = OutboxStoreGRDB(writer: writer)
  let audit = AuditLogGRDB(writer: writer)

  let provider = RecordingProvider(
    outcome,
    blocksFirstCall: blocksFirstProviderCall,
    providerState: providerState
  )
  let transport = RecordingTransport()
  let signal = OutboxSignal()
  let lanes = SessionLaneRegistry()
  let logger = TestLog.silent

  let agent = AgentRuntime(
    roster: makeSingleRouteRoster(provider: provider, wireModel: "gpt-4o"),
    typingIndicator: NoopTyping(),
    draftStreamer: NoopRichDraftStreaming(),
    streamingEnabled: false,
    costResolver: CostResolver(
      priceTable: .empty,
      referenceUSDPerToken: RunBudget.default.referenceUSDPerToken
    ),
    budget: .default,
    usageStore: usage,
    auditLog: audit,
    clock: ContinuousClock()
  )

  let imageCache = ImageCache()
  let turnRunner = TurnRunner(
    sessionMessages: sessionMessages,
    runs: runs,
    usageStore: usage,
    audit: audit,
    agent: agent,
    contextBuilder: makeAcceptanceContextBuilder(writer: writer, workspace: workspace),
    imageCache: imageCache,
    notifyOutbox: {
      signal.poke()
    },
    breaker: BudgetBreaker(budget: .default),
    delivery: transport,
    // Inert on purpose: these fixtures never resolve approvals, so no turn may reach a park.
    parker: InertApprovalParker(coordinator: ApprovalCoordinator()),
    approvalExpirySeconds: testApprovalExpirySeconds,
    journalCapture: nil,
    notifyJournal: {},
    logger: logger
  )

  let router = MessageRouter(
    processed: processed,
    sessionMessages: sessionMessages,
    commands: commands,
    memory: MemoryStoreGRDB(writer: writer),
    memoryCommands: MemoryCommandStoreGRDB(writer: writer),
    pendingConfirmations: PendingConfirmationRegistry(),
    botIdentity: BotIdentity(id: 900, username: "claw_bot"),
    accessControl: AccessControl(allowlist: allowlist, groupChats: []),
    delivery: transport,
    turnRunner: turnRunner,
    imageCache: imageCache,
    lanes: lanes,
    schedule: makeIdleScheduleSurface(writer: writer),
    images: images,
    coordinator: ApprovalCoordinator(),
    journalCapture: nil,
    notifyJournal: {},
    journal: nil,
    doctor: StubDoctorReporter(),
    logger: logger
  )

  let dispatcher = OutboxDispatcher(
    outbox: outbox,
    delivery: transport,
    signal: signal,
    logger: logger
  )

  return Stack(
    router: router,
    dispatcher: dispatcher,
    transport: transport,
    provider: provider,
    signal: signal,
    sessionMessages: sessionMessages,
    cursor: cursor,
    chatID: chatID,
    lanes: lanes
  )
}

private func makeStreamingStack(
  writer: any DatabaseWriter,
  allow chatID: Int64 = 42
) throws -> StreamingStack {
  let allowlist = AllowlistStoreGRDB(writer: writer)
  try allowlist.seedAllowlist(userIDs: [chatID])
  let processed = ProcessedUpdateStoreGRDB(writer: writer)
  let sessionMessages = SessionMessageStoreGRDB(writer: writer)
  let commands = CommandStoreGRDB(writer: writer)
  let runs = RunStoreGRDB(writer: writer)
  let usage = UsageStoreGRDB(writer: writer)
  let audit = AuditLogGRDB(writer: writer)
  let provider = StreamingAcceptanceProvider()
  let transport = RecordingTransport()
  let signal = OutboxSignal()
  let lanes = SessionLaneRegistry()
  let logger = TestLog.silent
  let draftStreamer = TelegramRichDraftStreamer(transport: transport)
  let agent = AgentRuntime(
    roster: makeSingleRouteRoster(provider: provider, wireModel: "gpt-4o"),
    typingIndicator: NoopTyping(),
    draftStreamer: draftStreamer,
    streamingEnabled: true,
    costResolver: CostResolver(
      priceTable: .empty,
      referenceUSDPerToken: RunBudget.default.referenceUSDPerToken
    ),
    budget: .default,
    usageStore: usage,
    auditLog: audit,
    // Parks the 3s per-send draft deadline and the wall deadline while the 250ms probe tick
    // elapses in ~1ms: these fixtures' transport never hangs, so ordering is gate-driven and
    // no test here waits out a real probe interval.
    clock: ScriptedClock.compressed(parkingAt: .seconds(3))
  )
  let imageCache = ImageCache()
  let turnRunner = TurnRunner(
    sessionMessages: sessionMessages,
    runs: runs,
    usageStore: usage,
    audit: audit,
    agent: agent,
    contextBuilder: makeAcceptanceContextBuilder(writer: writer),
    imageCache: imageCache,
    notifyOutbox: {
      signal.poke()
    },
    breaker: BudgetBreaker(budget: .default),
    delivery: transport,
    // Inert on purpose: these fixtures never resolve approvals, so no turn may reach a park.
    parker: InertApprovalParker(coordinator: ApprovalCoordinator()),
    approvalExpirySeconds: testApprovalExpirySeconds,
    journalCapture: nil,
    notifyJournal: {},
    logger: logger
  )
  let router = MessageRouter(
    processed: processed,
    sessionMessages: sessionMessages,
    commands: commands,
    memory: MemoryStoreGRDB(writer: writer),
    memoryCommands: MemoryCommandStoreGRDB(writer: writer),
    pendingConfirmations: PendingConfirmationRegistry(),
    botIdentity: BotIdentity(id: 900, username: "claw_bot"),
    accessControl: AccessControl(allowlist: allowlist, groupChats: []),
    delivery: transport,
    turnRunner: turnRunner,
    imageCache: imageCache,
    lanes: lanes,
    schedule: makeIdleScheduleSurface(writer: writer),
    coordinator: ApprovalCoordinator(),
    journalCapture: nil,
    notifyJournal: {},
    journal: nil,
    doctor: StubDoctorReporter(),
    logger: logger
  )
  return StreamingStack(
    router: router,
    transport: transport,
    provider: provider,
    signal: signal,
    chatID: chatID
  )
}

func makeStopNewStack(writer: any DatabaseWriter, allow chatID: Int64 = 42) throws -> StopNewStack {
  let allowlist = AllowlistStoreGRDB(writer: writer)
  try allowlist.seedAllowlist(userIDs: [chatID])

  let processed = ProcessedUpdateStoreGRDB(writer: writer)
  let sessionMessages = SessionMessageStoreGRDB(writer: writer)
  let commands = CommandStoreGRDB(writer: writer)
  let runs = RunStoreGRDB(writer: writer)
  let usage = UsageStoreGRDB(writer: writer)
  let outbox = OutboxStoreGRDB(writer: writer)
  let audit = AuditLogGRDB(writer: writer)

  let provider = StopNewProvider()
  let transport = RecordingTransport()
  let signal = OutboxSignal()
  let lanes = SessionLaneRegistry()
  let logger = TestLog.silent

  let agent = AgentRuntime(
    roster: makeSingleRouteRoster(provider: provider, wireModel: "gpt-4o"),
    typingIndicator: NoopTyping(),
    draftStreamer: NoopRichDraftStreaming(),
    streamingEnabled: false,
    costResolver: CostResolver(
      priceTable: .empty,
      referenceUSDPerToken: RunBudget.default.referenceUSDPerToken
    ),
    budget: .default,
    usageStore: usage,
    auditLog: audit,
    clock: ContinuousClock()
  )

  let imageCache = ImageCache()
  let turnRunner = TurnRunner(
    sessionMessages: sessionMessages,
    runs: runs,
    usageStore: usage,
    audit: audit,
    agent: agent,
    contextBuilder: makeAcceptanceContextBuilder(writer: writer),
    imageCache: imageCache,
    notifyOutbox: {
      signal.poke()
    },
    breaker: BudgetBreaker(budget: .default),
    delivery: transport,
    // Inert on purpose: these fixtures never resolve approvals, so no turn may reach a park.
    parker: InertApprovalParker(coordinator: ApprovalCoordinator()),
    approvalExpirySeconds: testApprovalExpirySeconds,
    journalCapture: nil,
    notifyJournal: {},
    logger: logger
  )

  let router = MessageRouter(
    processed: processed,
    sessionMessages: sessionMessages,
    commands: commands,
    memory: MemoryStoreGRDB(writer: writer),
    memoryCommands: MemoryCommandStoreGRDB(writer: writer),
    pendingConfirmations: PendingConfirmationRegistry(),
    botIdentity: BotIdentity(id: 900, username: "claw_bot"),
    accessControl: AccessControl(allowlist: allowlist, groupChats: []),
    delivery: transport,
    turnRunner: turnRunner,
    imageCache: imageCache,
    lanes: lanes,
    schedule: makeIdleScheduleSurface(writer: writer),
    coordinator: ApprovalCoordinator(),
    journalCapture: nil,
    notifyJournal: {},
    journal: nil,
    doctor: StubDoctorReporter(),
    logger: logger
  )

  return StopNewStack(
    router: router,
    transport: transport,
    provider: provider,
    signal: signal,
    outbox: outbox,
    chatID: chatID
  )
}

@Suite(.timeLimit(.minutes(1)))
struct LLMTurnPersistenceAcceptanceTests {
  private func runStates(_ writer: any DatabaseWriter) throws -> [String] {
    try writer.read { db in
      try String.fetchAll(db, sql: "SELECT state FROM runs ORDER BY id ASC")
    }
  }

  private func waitForOutboxPoke(_ signal: OutboxSignal) async {
    var iterator = signal.notifications.makeAsyncIterator()
    _ = await iterator.next()
  }

  private func waitForRunStates(
    _ writer: any DatabaseWriter,
    signal: OutboxSignal,
    expected: [String]
  ) async throws {
    var notifications = signal.notifications.makeAsyncIterator()
    while try runStates(writer) != expected {
      guard await notifications.next() != nil else {
        break
      }
    }
    #expect(try runStates(writer) == expected)
  }

  @Test
  func postSendStreamingFailureDoesNotIssueBlockingFallback() async throws {
    // given
    let queue = try TestDatabase.make()
    let stack = try makeStreamingStack(writer: queue)

    // when
    let outcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 503, from: stack.chatID, text: "drop")
    )
    let sentDraft = await stack.transport.firstDraft.waitUntilOpen()
    stack.provider.release.open()
    try #require(sentDraft)
    try await waitForRunStates(queue, signal: stack.signal, expected: [RunState.failed.rawValue])

    // then
    #expect(outcome == .processed)
    #expect(await stack.transport.drafts.isEmpty == false)
    #expect(await stack.provider.streamCalls == 1)
    #expect(await stack.provider.completeCalls == 0)
  }

  /// §1: the conversation survives a restart. A turn processed against a file-backed pool, with the
  /// cursor advanced, is fully recoverable after reopening the same file: the offset persists and
  /// both the user message and the committed assistant reply are still in history.
  @Test
  func cursorAndHistorySurviveRestart() async throws {
    // given — a file-backed pool so the state outlives the "process"
    let path = makeTempDatabasePath(prefix: "claw-restart")
    defer { try? FileManager.default.removeItem(atPath: path) }
    let sessionKey = SessionKey.telegramDM(chatID: 42)

    // when — first run: process a turn, then advance the cursor (the poller's last step). The scope
    // releases the pool, modeling the process exiting.
    do {
      let pool = try ClawDatabase.makePool(path: path)
      try ClawDatabase.migrate(pool)
      let stack = try makeStack(writer: pool, outcome: .respond("stub answer"))
      await stack.router.handle(rawUpdate: textUpdate(id: 100, from: stack.chatID, text: "hello"))
      try await waitForRunStates(pool, signal: stack.signal, expected: [RunState.done.rawValue])
      try stack.cursor.advanceCursor(to: 100)
    }

    // then — restart: fresh stores on the same file recover the cursor and the conversation
    let reopened = try ClawDatabase.openStores(path: path)
    #expect(try reopened.cursor.loadCursor() == 100)

    let sessionID = try reopened.sessionMessages.loadOrCreateSession(
      sessionKey: sessionKey,
      now: Date()
    )
    let history = try reopened.sessionMessages.loadContextSnapshot(
      sessionID: sessionID,
      throughMessageID: .max,
      limit: 50
    ).history
    #expect(
      history.contains {
        $0.role == .user && $0.content == "hello"
      }
    )
    #expect(
      history.contains {
        $0.role == .assistant && $0.content == "stub answer"
      }
    )
  }

  @Test
  func twoQuickMessagesRunFifoAndFirstContextExcludesSecond() async throws {
    // given
    let queue = try TestDatabase.make()
    let stack = try makeStack(
      writer: queue,
      outcome: .respond("stub answer"),
      blocksFirstProviderCall: true
    )
    let sessionID = try stack.sessionMessages.loadOrCreateSession(
      sessionKey: SessionKey.telegramDM(chatID: stack.chatID),
      now: Date()
    )
    let gate = AsyncGate()
    defer { gate.open() }
    _ = await stack.lanes.enqueue(sessionID: sessionID, runID: -1) {
      await gate.wait()
    }

    // when
    let firstOutcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 1, from: stack.chatID, text: "first")
    )
    let secondOutcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 2, from: stack.chatID, text: "second")
    )
    #expect(firstOutcome == .processed)
    #expect(secondOutcome == .processed)
    #expect(await stack.provider.requests.isEmpty)
    gate.open()
    await stack.provider.waitForRequestCount(1)
    #expect(await stack.provider.requests.count == 1)
    await stack.provider.releaseFirstCall()
    await stack.provider.waitForRequestCount(2)
    try await waitForRunStates(
      queue,
      signal: stack.signal,
      expected: [RunState.done.rawValue, RunState.done.rawValue]
    )

    // then
    let requests = await stack.provider.requests
    let firstContents = requests[0].map(\.content.text)
    let secondContents = requests[1].map(\.content.text)
    #expect(firstContents.contains("first"))
    #expect(firstContents.contains("second") == false)
    #expect(secondContents.contains("second"))
    let assistantRunIDs = try await queue.read { db in
      try Int64.fetchAll(
        db,
        sql: "SELECT run_id FROM messages WHERE role = 'assistant' ORDER BY id ASC"
      )
    }
    let runIDs = try await queue.read { db in
      try Int64.fetchAll(db, sql: "SELECT id FROM runs ORDER BY id ASC")
    }
    #expect(runIDs.count == 2)
    #expect(assistantRunIDs == runIDs)  // one assistant reply per run, in run order
    #expect(assistantRunIDs[0] < assistantRunIDs[1])  // strictly ascending, not the literal [1, 2]
  }

  @Test
  func stopMidTurnCancelsRunAndNextPlainMessageStillReplies() async throws {
    // given
    let queue = try TestDatabase.make()
    let stack = try makeStopNewStack(writer: queue)

    // when
    let firstOutcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 1, from: stack.chatID, text: "before stop")
    )
    await stack.provider.waitForRequestCount(1)
    let stopOutcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 2, from: stack.chatID, text: "/stop")
    )
    let afterStopOutcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 3, from: stack.chatID, text: "after stop")
    )
    await stack.provider.waitForRequestCount(2)
    await waitForOutboxPoke(stack.signal)

    // then
    #expect(firstOutcome == .processed)
    #expect(stopOutcome == .processed)
    #expect(afterStopOutcome == .processed)
    #expect(try runStates(queue) == [RunState.cancelled.rawValue, RunState.done.rawValue])
    #expect(
      await stack.transport.sent.contains {
        $0.text == CommandReplies.stopped
      }
    )
    #expect(try stack.outbox.pendingOutbound().map(\.payload) == ["fresh reply"])
  }

  @Test
  func newSupersedesRunningAndQueuedRunsAndClearsContextWindow() async throws {
    // given
    let queue = try TestDatabase.make()
    let stack = try makeStopNewStack(writer: queue)

    // when
    let firstOutcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 1, from: stack.chatID, text: "before one")
    )
    await stack.provider.waitForRequestCount(1)
    let secondOutcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 2, from: stack.chatID, text: "before two")
    )
    let newOutcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 3, from: stack.chatID, text: "/new")
    )
    let afterNewOutcome = await stack.router.handle(
      rawUpdate: textUpdate(id: 4, from: stack.chatID, text: "after new")
    )
    await stack.provider.waitForRequestCount(2)
    await waitForOutboxPoke(stack.signal)

    // then
    #expect(firstOutcome == .processed)
    #expect(secondOutcome == .processed)
    #expect(newOutcome == .processed)
    #expect(afterNewOutcome == .processed)
    #expect(
      try runStates(queue) == [
        RunState.superseded.rawValue,
        RunState.superseded.rawValue,
        RunState.done.rawValue,
      ]
    )
    #expect(
      await stack.transport.sent.contains {
        $0.text == CommandReplies.freshConversation
      }
    )

    let requests = await stack.provider.requests
    try #require(requests.count == 2)
    let secondRequestContent = requests[1].map(\.content.text)
    #expect(secondRequestContent.contains("after new"))
    #expect(secondRequestContent.contains("before one") == false)
    #expect(secondRequestContent.contains("before two") == false)
    #expect(try stack.outbox.pendingOutbound().map(\.payload) == ["fresh reply"])
  }

  /// §8: opaque provider replay state round-trips onto the assistant anchor through real GRDB, yet its
  /// bytes never reach any owner-readable text sink. Every absence is paired with a live positive on
  /// the same turn: the ordinary reply text IS indexed by FTS and IS the outbox payload, while the
  /// replay marker is in none of FTS, message content, the outbox, or the audit trail.
  @Test
  func providerReplayStateRoundTripsButStaysOutOfFTSOutboxAndAudit() async throws {
    // given — a reply carrying a distinctive replay-state payload
    let queue = try TestDatabase.make()
    let marker = "REPLAYSTATESECRETMARKER7f3c"
    let state = ProviderExchangeState(
      issuer: "openai-chatgpt-responses-v1:acc",
      payload: Data(marker.utf8)
    )
    let stack = try makeStack(writer: queue, outcome: .respond("stub answer"), providerState: state)

    // when
    await stack.router.handle(rawUpdate: textUpdate(id: 1, from: stack.chatID, text: "hello"))
    try await waitForRunStates(queue, signal: stack.signal, expected: [RunState.done.rawValue])
    await stack.dispatcher.drainOnce()

    // then — the assistant anchor kept its provider state (round-trip through real GRDB)
    let storedStateHasMarker = try await queue.read { db -> Bool in
      let blob = try Data.fetchOne(
        db,
        sql: """
          SELECT provider_state FROM messages WHERE role = 'assistant' \
          AND provider_state IS NOT NULL
          """
      )
      return blob.map {
        (String(bytes: $0, encoding: .utf8) ?? "").contains(marker)
      } ?? false
    }
    #expect(storedStateHasMarker)

    // then — live positives: the ordinary reply IS in message content, FTS, and the outbox payload
    let matches = try await queue.read { db -> (contentHit: Int, ftsHit: Int, outboxHit: Int) in
      let contentHit =
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM messages WHERE content LIKE '%stub answer%'"
        ) ?? 0
      let ftsHit =
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM messages_fts WHERE messages_fts MATCH 'answer'"
        ) ?? 0
      let outboxHit =
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM outbound_deliveries WHERE payload LIKE '%stub answer%'"
        ) ?? 0
      return (contentHit, ftsHit, outboxHit)
    }
    #expect(matches.contentHit >= 1)
    #expect(matches.ftsHit >= 1)
    #expect(matches.outboxHit >= 1)

    // then — the replay marker is absent from every owner-readable text sink
    let leaks = try await queue.read { db -> (content: Int, fts: Int, outbox: Int, audit: Int) in
      let content =
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM messages WHERE content LIKE ?",
          arguments: ["%\(marker)%"]
        ) ?? 0
      let fts =
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM messages_fts WHERE messages_fts MATCH ?",
          arguments: [marker]
        ) ?? 0
      let outbox =
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM outbound_deliveries WHERE payload LIKE ?",
          arguments: ["%\(marker)%"]
        ) ?? 0
      let audit =
        try Int.fetchOne(
          db,
          sql: "SELECT COUNT(*) FROM audit_events WHERE args_redacted LIKE ?",
          arguments: ["%\(marker)%"]
        ) ?? 0
      return (content, fts, outbox, audit)
    }
    #expect(leaks.content == 0)
    #expect(leaks.fts == 0)
    #expect(leaks.outbox == 0)
    #expect(leaks.audit == 0)
  }
}  // swiftlint:enable function_body_length
