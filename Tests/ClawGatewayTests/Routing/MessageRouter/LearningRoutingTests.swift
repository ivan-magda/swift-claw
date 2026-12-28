import ClawAgent
import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

@Suite
struct LearningRoutingTests {
  @Test
  func redeliveredOldYesDoesNotClearANewerResetSlot() async throws {
    // given
    let harness = try Harness.make()
    let first = try harness.createJob(label: "first")
    let second = try harness.createJob(label: "second")
    _ = try TestLearningFixtures(writer: harness.queue).seedArmedJob(
      jobID: first.id,
      now: harness.now
    )
    _ = try TestLearningFixtures(writer: harness.queue).seedArmedJob(
      jobID: second.id,
      now: harness.now
    )
    _ = await harness.router.handle(
      rawUpdate: textUpdate(id: 30, from: 42, text: "/learning reset \(first.id)")
    )
    let oldYes = textUpdate(id: 31, from: 42, text: "yes")
    _ = await harness.router.handle(rawUpdate: oldYes)
    _ = await harness.router.handle(
      rawUpdate: textUpdate(id: 32, from: 42, text: "/learning reset \(second.id)")
    )
    let sessionID = try harness.ownerSessionID()

    // when
    let replay = await harness.router.handle(rawUpdate: oldYes)

    // then — clearing before the fused claim result lets a stale delivery erase newer intent.
    #expect(replay == .skipped)
    #expect(try harness.learningEpoch(jobID: second.id) == LearningEpoch(1))
    #expect(
      await harness.pendingConfirmations.pending(sessionID: sessionID)
        == .learningReset(jobID: second.id)
    )
  }
}

extension LearningRoutingTests {
  struct Harness {
    let queue: DatabaseQueue
    let router: MessageRouter
    let jobs: ScheduledJobStoreGRDB
    let pendingConfirmations: PendingConfirmationRegistry
    let now = Date(timeIntervalSince1970: 1_782_000_600)

    static func make(
      secretValues: [String] = [],
      outboxSignal: OutboxSignal? = nil
    ) throws -> Harness {
      let queue = try TestDatabase.make()
      let allowlist = AllowlistStoreGRDB(writer: queue)
      try allowlist.seedAllowlist(userIDs: [42])
      let transport = RecordingTransport()
      let dispatcher = FakeTurnRunner()
      let jobs = ScheduledJobStoreGRDB(writer: queue, learningEnabled: false)
      let learning = ScheduledLearningStoreGRDB(writer: queue)
      let pendingConfirmations = PendingConfirmationRegistry()
      let router = MessageRouter(
        processed: ProcessedUpdateStoreGRDB(writer: queue),
        sessionMessages: SessionMessageStoreGRDB(writer: queue),
        commands: CommandStoreGRDB(writer: queue),
        memory: MemoryStoreGRDB(writer: queue),
        memoryCommands: MemoryCommandStoreGRDB(writer: queue),
        pendingConfirmations: pendingConfirmations,
        botIdentity: BotIdentity(id: 900, username: "claw_bot"),
        accessControl: AccessControl(allowlist: allowlist, groupChats: []),
        delivery: transport,
        turnRunner: dispatcher,
        imageCache: ImageCache(),
        lanes: SessionLaneRegistry(),
        schedule: makeIdleScheduleSurface(writer: queue),
        learningStore: learning,
        learningRedactor: SecretRedactor(secretValues: secretValues),
        learningOutboxSignal: outboxSignal,
        coordinator: ApprovalCoordinator(),
        journalCapture: nil,
        notifyJournal: {},
        journal: nil,
        doctor: StubDoctorReporter(),
        logger: TestLog.silent
      )
      return Harness(
        queue: queue,
        router: router,
        jobs: jobs,
        pendingConfirmations: pendingConfirmations
      )
    }

    func createJob(label: String) throws -> ScheduledJob {
      try jobs.create(
        NewScheduledJob(
          ownerChatID: 42,
          label: label,
          prompt: "Summarize",
          recurrence: nil,
          timezone: "Europe/Berlin",
          nextOccurrence: now
        ),
        now: now
      )
    }

    func learningEpoch(jobID: Int64) throws -> LearningEpoch? {
      try queue.read { db in
        try Int64.fetchOne(
          db,
          sql: "SELECT learning_epoch FROM job_learning_state WHERE job_id = ?",
          arguments: [jobID]
        ).map(LearningEpoch.init)
      }
    }

    func ownerSessionID() throws -> Int64 {
      let sessionID = try SessionMessageStoreGRDB(writer: queue).findSession(
        sessionKey: SessionKey.telegramDM(chatID: 42)
      )
      guard let sessionID else {
        throw StoreError.unexpected("owner session is missing")
      }
      return sessionID
    }
  }
}
