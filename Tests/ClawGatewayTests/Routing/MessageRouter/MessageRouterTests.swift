import ClawAgent
import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Logging
import Testing

@testable import ClawGateway

@Suite
struct MessageRouterTests {
  private struct Harness {
    let router: MessageRouter
    let transport: RecordingTransport
    let dispatcher: FakeTurnRunner
    let sessionMessages: SessionMessageStoreGRDB
    let queue: DatabaseQueue

    /// What a forum topic's session remembers, whether the bot answered any of it or not.
    func topicHistory(chatID: Int64, threadID: Int64?) throws -> [StoredMessage] {
      let key = SessionKey.telegramTopic(chatID: chatID, threadID: threadID)
      guard let sessionID = try sessionMessages.findSession(sessionKey: key) else {
        return []
      }
      return try sessionMessages.loadContextSnapshot(
        sessionID: sessionID,
        throughMessageID: Int64.max,
        limit: 50
      ).history
    }

    func runCount() throws -> Int {
      try queue.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM runs") ?? -1
      }
    }
  }

  private func makeHarness(
    allowed: [Int64],
    groupChats: Set<Int64> = [],
    doctor: any DoctorReporting = StubDoctorReporter(),
    logger: Logger = TestLog.silent
  ) throws -> Harness {
    let queue = try TestDatabase.make()
    let allowlist = AllowlistStoreGRDB(writer: queue)
    try allowlist.seedAllowlist(userIDs: allowed)

    let transport = RecordingTransport()
    let dispatcher = FakeTurnRunner()
    let sessionMessages = SessionMessageStoreGRDB(writer: queue)
    let router = MessageRouter(
      processed: ProcessedUpdateStoreGRDB(writer: queue),
      sessionMessages: sessionMessages,
      commands: CommandStoreGRDB(writer: queue),
      memory: MemoryStoreGRDB(writer: queue),
      memoryCommands: MemoryCommandStoreGRDB(writer: queue),
      pendingConfirmations: PendingConfirmationRegistry(),
      botIdentity: BotIdentity(id: 900, username: "claw_bot"),
      accessControl: AccessControl(allowlist: allowlist, groupChats: groupChats),
      delivery: transport,
      turnRunner: dispatcher,
      imageCache: ImageCache(),
      lanes: SessionLaneRegistry(),
      schedule: makeIdleScheduleSurface(writer: queue),
      coordinator: ApprovalCoordinator(),
      journalCapture: nil,
      notifyJournal: {},
      journal: nil,
      doctor: doctor,
      logger: logger
    )

    return Harness(
      router: router,
      transport: transport,
      dispatcher: dispatcher,
      sessionMessages: sessionMessages,
      queue: queue
    )
  }

  // Access is decided once, before any command parse; each row is a surface a stranger could probe.
  // `<job>` stands for the seeded job's id, so the verb rows aim at a real, active job.
  @Test(arguments: [
    "let me in",
    "/skills",
    "/remember steal this",
    "/memory",
    "/schedule every weekday at 7am",
    "/schedule list",
    "/pause <job>",
    "/runnow <job>",
    "/help",
  ])
  func strangerTextNeverReachesAnySurface(template: String) async throws {
    // given — owner state a stranger must neither read nor change
    let scan = SkillScanResult(
      descriptors: [skillDescriptor(name: "private-skill", description: "Owner only.")],
      warnings: [.invalidSkillManifest(skill: "private-broken")]
    )
    let harness = try makeHarness(allowed: [42], doctor: StubDoctorReporter(skillScans: [scan]))
    _ = try MemoryCommandStoreGRDB(writer: harness.queue).applyRemember(
      updateID: -1,
      item: NewMemoryItem(text: "secret fact", kind: .user, sessionID: nil),
      now: Date(timeIntervalSince1970: 86_400)
    )
    let jobs = ScheduledJobStoreGRDB(writer: harness.queue)
    let job = try jobs.create(
      NewScheduledJob(
        ownerChatID: 42,
        label: "morning digest",
        prompt: "Summarize my unread items",
        recurrence: SchedulingRuleFixtures.weekdayEnvelope(
          zone: try #require(TimeZone(identifier: "Europe/Berlin"))
        ),
        timezone: "Europe/Berlin",
        nextOccurrence: SchedulingTestClock.tuesdaySevenBerlin
      ),
      now: SchedulingTestClock.mondayNoonBerlin
    )
    let text = template.replacingOccurrences(of: "<job>", with: String(job.id))

    // when
    let outcome = await harness.router.handle(rawUpdate: textUpdate(id: 1, from: 7, text: text))

    // then — fail-closed: only the private-bot reply, no turn, and nothing read or written
    #expect(outcome == .processed)
    #expect(await harness.transport.sent.map(\.text) == [MessageRouter.privateBotText])
    #expect(await harness.dispatcher.calls.isEmpty)
    #expect(try runStates(harness.queue).isEmpty)
    #expect(try messageCount(harness.queue, content: text) == 0)
    #expect(try memoryItemCount(harness.queue) == 1)
    #expect(try jobs.listAll().map(\.status) == [.active])
  }

  /// An untitled room still logs a readable label, so the operator can tell it from a titled one.
  static let unlistedRooms: [(chatID: Int64, kind: ChatKind, title: String?, label: String)] = [
    (chatID: -1_001, kind: .supergroup, title: "Podlodka iOS Crew", label: "Podlodka iOS Crew"),
    (chatID: -1_002, kind: .group, title: nil, label: "(untitled)"),
  ]

  @Test(arguments: MessageRouterTests.unlistedRooms)
  func unlistedGroupMessageSendsNothingAndLogsTheChatID(
    chatID: Int64,
    kind: ChatKind,
    title: String?,
    label: String
  ) async throws {
    // given — the bot was added to a group nobody put in CLAW_GROUP_CHATS
    let capture = RecordingLogCapture()
    let harness = try makeHarness(allowed: [42], logger: capture.logger())

    // when — even the owner writes there
    let outcome = await harness.router.handle(
      rawUpdate: textUpdate(
        id: 1,
        from: 42,
        chat: chatID,
        text: "hello",
        chatKind: kind,
        chatTitle: title
      )
    )

    // then — silence in the room, but a trace the operator can read the chat id out of
    #expect(outcome == .skipped)
    #expect(await harness.transport.sent.isEmpty)
    #expect(await harness.dispatcher.calls.isEmpty)
    let logged = try #require(
      capture.entries.first { entry in
        entry.level == .info
      }
    )
    #expect(logged.message.contains(String(chatID)))
    #expect(logged.message.contains(label))
  }

  @Test
  func unaddressedGroupChatterIsStoredButRunsNoTurnAndSaysNothing() async throws {
    // given
    let harness = try makeHarness(allowed: [42], groupChats: [-1_001])

    // when — two attendees talk to each other in the room the bot sits in
    let outcome = await harness.router.handle(
      rawUpdate: textUpdate(
        id: 1,
        from: 7,
        chat: -1_001,
        text: "anyone else stuck on the wifi",
        chatKind: .supergroup,
        messageThreadID: 5,
        senderDisplayName: "Ada"
      )
    )

    // then — the bot stays out of it, but the topic remembers who said what
    #expect(outcome == .processed)
    #expect(await harness.dispatcher.calls.isEmpty)
    #expect(await harness.transport.sent.isEmpty)
    #expect(
      try harness.topicHistory(chatID: -1_001, threadID: 5).map(\.content) == [
        "Ada: anyone else stuck on the wifi",
      ]
    )
    #expect(try harness.runCount() == 0)
  }

  private func runStates(_ queue: DatabaseQueue) throws -> [Int64: String] {
    try queue.read { db in
      let rows = try Row.fetchAll(db, sql: "SELECT id, state FROM runs")
      return Dictionary(
        uniqueKeysWithValues: rows.map { row in
          (row["id"] as Int64, row["state"] as String)
        }
      )
    }
  }

  private func memoryItemCount(_ queue: DatabaseQueue) throws -> Int {
    try queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM memory_items") ?? 0
    }
  }

  private func messageCount(_ queue: DatabaseQueue, content: String) throws -> Int {
    try queue.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM messages WHERE content = ?",
        arguments: [content]
      ) ?? 0
    }
  }

  private func skillDescriptor(name: String, description: String) -> SkillDescriptor {
    SkillDescriptor(
      name: name,
      description: description,
      directory: URL(fileURLWithPath: "/tmp/skills/\(name)")
    )
  }
}
