import ClawAgent
import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

@Suite
struct ScheduleVerbRoutingTests {
  /// Monday 2026-07-06 12:00:00 UTC == 14:00 Europe/Berlin.
  private static let fixedNow = SchedulingTestClock.mondayNoonBerlin
  /// Tuesday 2026-07-07 07:00 Europe/Berlin == 05:00 UTC — the next daily-07:00 fire.
  private static let nextDailyFire = SchedulingTestClock.tuesdaySevenBerlin

  private struct Harness {
    let router: MessageRouter

    let dispatcher: FakeTurnRunner

    let jobs: ScheduledJobStoreGRDB
  }

  private func makeHarness() throws -> Harness {
    let queue = try TestDatabase.make()
    try AllowlistStoreGRDB(writer: queue).seedAllowlist(userIDs: [42])
    let transport = RecordingTransport()
    let dispatcher = FakeTurnRunner()
    let router = MessageRouter(
      processed: ProcessedUpdateStoreGRDB(writer: queue),
      sessionMessages: SessionMessageStoreGRDB(writer: queue),
      commands: CommandStoreGRDB(writer: queue),
      memory: MemoryStoreGRDB(writer: queue),
      memoryCommands: MemoryCommandStoreGRDB(writer: queue),
      pendingConfirmations: PendingConfirmationRegistry(),
      botIdentity: BotIdentity(id: 900, username: "claw_bot"),
      accessControl: AccessControl(allowlist: AllowlistStoreGRDB(writer: queue), groupChats: []),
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
      now: {
        Self.fixedNow
      },
      logger: TestLog.silent
    )
    return Harness(
      router: router,
      dispatcher: dispatcher,
      jobs: ScheduledJobStoreGRDB(writer: queue)
    )
  }

  /// Seeds one ACTIVE daily-07:00-Berlin job directly through the plain-insert store method
  /// (the arm flow is Task 16's suite; verbs only need an existing row).
  @discardableResult
  private func seedDailyJob(
    _ harness: Harness,
    nextOccurrence: Date = ScheduleVerbRoutingTests.nextDailyFire
  ) throws -> ScheduledJob {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
    let rule = Calendar.RecurrenceRule(
      calendar: calendar,
      frequency: .daily,
      hours: [7],
      minutes: [0],
      seconds: [0]
    )
    return try harness.jobs.create(
      NewScheduledJob(
        ownerChatID: 42,
        label: "morning digest",
        prompt: "Summarize my unread items",
        recurrence: RecurrenceEnvelope(schemaVersion: 1, rule: rule),
        timezone: "Europe/Berlin",
        nextOccurrence: nextOccurrence
      ),
      now: Self.fixedNow
    )
  }

  @Test
  func redeliveredRunNowFiresOnlyOnce() async throws {
    // given
    let harness = try makeHarness()
    let seeded = try seedDailyJob(harness)
    await harness.router.handle(
      rawUpdate: textUpdate(id: 1, from: 42, text: "/runnow \(seeded.id)")
    )
    try #require(await harness.dispatcher.firstCall.waitUntilOpen())

    // when — the SAME update id again (Telegram redelivery; §5.4's idempotency claim)
    let outcome = await harness.router.handle(
      rawUpdate: textUpdate(id: 1, from: 42, text: "/runnow \(seeded.id)")
    )

    // then
    #expect(outcome == .skipped)
    #expect(await harness.dispatcher.calls.count == 1)
  }
}
