import ClawAgent
import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import Testing

@testable import ClawGateway

@Suite
struct ScheduleInteractionTests {
  private static let fixedNow = SchedulingTestClock.mondayNoonBerlin

  private static let morningDraft = ScheduleDraft(
    label: "morning digest",
    prompt: "Summarize my unread items",
    schedule: DraftSchedule(kind: .weekdays, time: "07:00", timezone: "Europe/Berlin")
  )

  private struct Harness {
    let router: MessageRouter

    let pending: PendingConfirmationRegistry

    let jobs: ScheduledJobStoreGRDB
    let sessions: SessionMessageStoreGRDB
  }

  private func makeHarness(
    parseResults: [ScheduleDraftParseResult] = [.draft(Self.morningDraft)]
  ) throws -> Harness {
    let queue = try TestDatabase.make()
    try AllowlistStoreGRDB(writer: queue).seedAllowlist(userIDs: [42])
    let transport = RecordingTransport()
    let dispatcher = FakeTurnRunner()
    let pending = PendingConfirmationRegistry()
    let router = MessageRouter(
      processed: ProcessedUpdateStoreGRDB(writer: queue),
      sessionMessages: SessionMessageStoreGRDB(writer: queue),
      commands: CommandStoreGRDB(writer: queue),
      memory: MemoryStoreGRDB(writer: queue),
      memoryCommands: MemoryCommandStoreGRDB(writer: queue),
      pendingConfirmations: pending,
      botIdentity: BotIdentity(id: 900, username: "claw_bot"),
      accessControl: AccessControl(allowlist: AllowlistStoreGRDB(writer: queue), groupChats: []),
      delivery: transport,
      turnRunner: dispatcher,
      imageCache: ImageCache(),
      lanes: SessionLaneRegistry(),
      schedule: ScheduleSurface(
        parser: FakeDraftParser(results: parseResults),
        validator: ScheduleDraftValidator(minIntervalMinutes: 5, defaultTimezone: .gmt),
        calculator: OccurrenceCalculator(),
        jobs: ScheduledJobStoreGRDB(writer: queue),
        commands: ScheduleCommandStoreGRDB(writer: queue)
      ),
      coordinator: ApprovalCoordinator(),
      journalCapture: nil,
      notifyJournal: {},
      journal: nil,
      doctor: StubDoctorReporter(),
      now: {
        Self.fixedNow
      },
      logger: TestLog.silent
    )
    return Harness(
      router: router,
      pending: pending,
      jobs: ScheduledJobStoreGRDB(writer: queue),
      sessions: SessionMessageStoreGRDB(writer: queue)
    )
  }

  private func ownerSessionID(_ harness: Harness) throws -> Int64 {
    try #require(try harness.sessions.findSession(sessionKey: SessionKey.telegramDM(chatID: 42)))
  }

  private func parkDraft(_ harness: Harness, updateID: Int64 = 1) async {
    await harness.router.handle(
      rawUpdate: textUpdate(id: updateID, from: 42, text: "/schedule every weekday at 7am")
    )
  }

  @Test
  func cancelCommandCancelsAJobNotTheParkedDraft() async throws {
    // given — a seeded job AND a parked draft for the same session
    let harness = try makeHarness()
    let seeded = try harness.jobs.create(
      NewScheduledJob(
        ownerChatID: 42,
        label: "one reminder",
        prompt: "Send the report reminder",
        recurrence: nil,
        timezone: "Europe/Berlin",
        nextOccurrence: Date(timeIntervalSince1970: 1_783_486_800)
      ),
      now: Self.fixedNow
    )
    await parkDraft(harness)
    let sessionID = try ownerSessionID(harness)

    // when — /cancel-the-COMMAND targets the job
    await harness.router.handle(
      rawUpdate: textUpdate(id: 2, from: 42, text: "/cancel \(seeded.id)")
    )

    // then — job cancelled, draft still parked, and "yes" still arms it
    let job = try #require(try harness.jobs.job(id: seeded.id))
    #expect(job.status == .cancelled)
    #expect(await harness.pending.pending(sessionID: sessionID) != nil)
    await harness.router.handle(rawUpdate: textUpdate(id: 3, from: 42, text: "yes"))
    #expect(try harness.jobs.listAll().count == 2)
  }
}
