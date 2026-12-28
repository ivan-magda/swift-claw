import ClawAgent
import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

@Suite
struct ScheduleRoutingTests {
  /// Monday 2026-07-06 12:00:00 UTC == 14:00 Europe/Berlin. Injected — no real clocks.
  private static let fixedNow = SchedulingTestClock.mondayNoonBerlin

  private static let weekdayDraft = ScheduleDraft(
    label: "morning digest",
    prompt: "Summarize my unread items",
    schedule: DraftSchedule(kind: .weekdays, time: "07:00", timezone: "Europe/Berlin")
  )

  private struct Harness {
    let router: MessageRouter

    let transport: RecordingTransport

    let pending: PendingConfirmationRegistry

    let jobs: ScheduledJobStoreGRDB
    let queue: DatabaseQueue
  }

  private func makeHarness(
    parseResults: [ScheduleDraftParseResult] = [.draft(Self.weekdayDraft)]
  ) throws -> Harness {
    let queue = try TestDatabase.make()
    try AllowlistStoreGRDB(writer: queue).seedAllowlist(userIDs: [42])
    let transport = RecordingTransport()
    let dispatcher = FakeTurnRunner()
    let parser = FakeDraftParser(results: parseResults)
    let pending = PendingConfirmationRegistry()
    let router = Self.makeRouter(
      queue: queue,
      transport: transport,
      dispatcher: dispatcher,
      parser: parser,
      pending: pending
    )
    return Harness(
      router: router,
      transport: transport,
      pending: pending,
      jobs: ScheduledJobStoreGRDB(writer: queue),
      queue: queue
    )
  }

  /// A standalone factory so the restart test can rebuild the router (fresh ephemeral registry)
  /// over the SAME database — the DB-reopen-as-restart house pattern, registry edition.
  private static func makeRouter(
    queue: DatabaseQueue,
    transport: RecordingTransport,
    dispatcher: FakeTurnRunner,
    parser: FakeDraftParser,
    pending: PendingConfirmationRegistry
  ) -> MessageRouter {
    MessageRouter(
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
        parser: parser,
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
  }

  private func jobCount(_ harness: Harness) throws -> Int {
    try harness.jobs.listAll().count
  }

  /// The confirm preview anchors on the parked draft's `firstOccurrence`, so arming must too —
  /// anchoring on arm-time `now` instead would re-phase the whole everyNMinutes chain off what
  /// the owner just confirmed (preamble deviation #1: phase-continuous from preview to fire).
  @Test
  func armPreservesEveryNMinutesPhaseFromThePreview() async throws {
    // given — a 30-minute draft parked with a past, off-now-phase firstOccurrence (:05/:35)
    let harness = try makeHarness()
    await harness.router.handle(
      rawUpdate: textUpdate(id: 1, from: 42, text: "/schedule every weekday at 7am Berlin")
    )
    let sessionID = try #require(
      try SessionMessageStoreGRDB(writer: harness.queue).findSession(
        sessionKey: SessionKey.telegramDM(chatID: 42)
      )
    )
    let calendar: Calendar = try {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
      return calendar
    }()
    let rule = Calendar.RecurrenceRule(
      calendar: calendar,
      frequency: .minutely,
      interval: 30,
      seconds: [0]
    )
    let stale = ValidatedSchedule(
      label: "heartbeat",
      prompt: "Post the heartbeat",
      recurrence: RecurrenceEnvelope(schemaVersion: 1, rule: rule),
      timezone: "Europe/Berlin",
      firstOccurrence: Date(timeIntervalSince1970: 1_783_337_700)
    )
    await harness.pending.park(.scheduleArm(stale), sessionID: sessionID)

    // when
    let outcome = await harness.router.handle(rawUpdate: textUpdate(id: 2, from: 42, text: "yes"))

    // then — next :05/:35-phase fire after now (12:05), not the re-phased :00/:30 (12:30)
    #expect(outcome == .processed)
    let jobs = try harness.jobs.listAll()
    #expect(jobs.count == 1)
    let job = try #require(jobs.first)
    #expect(job.nextOccurrence == Date(timeIntervalSince1970: 1_783_339_500))
  }

  /// A parked one-shot confirmed after its only instant already passed cannot be salvaged: arming
  /// it would silently misfire to COMPLETED with no run, so it is rejected instead (M1).
  @Test
  func armOfAOneShotWhoseInstantPassedIsRejected() async throws {
    // given — a one-shot draft whose parked firstOccurrence is an hour in the past
    let harness = try makeHarness()
    await harness.router.handle(
      rawUpdate: textUpdate(id: 1, from: 42, text: "/schedule every weekday at 7am Berlin")
    )
    let sessionID = try #require(
      try SessionMessageStoreGRDB(writer: harness.queue).findSession(
        sessionKey: SessionKey.telegramDM(chatID: 42)
      )
    )
    let stale = ValidatedSchedule(
      label: "send report",
      prompt: "Send the report reminder",
      recurrence: nil,
      timezone: "Europe/Berlin",
      firstOccurrence: Self.fixedNow.addingTimeInterval(-3_600)
    )
    await harness.pending.park(.scheduleArm(stale), sessionID: sessionID)

    // when
    let outcome = await harness.router.handle(rawUpdate: textUpdate(id: 2, from: 42, text: "yes"))

    // then — nothing armed, owner told to reschedule, slot cleared
    #expect(outcome == .processed)
    #expect(try jobCount(harness) == 0)
    #expect(await harness.transport.sent.last?.text == ScheduleReplies.armExpired)
    #expect(await harness.pending.pending(sessionID: sessionID) == nil)
  }
}
