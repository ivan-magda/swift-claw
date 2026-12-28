import ClawTestSupport
import Foundation
import Testing

@testable import ClawCore

@Suite
struct OccurrencePolicyTests {
  private let policy = OccurrencePolicy()
  private let utc = TimeZone(identifier: "UTC")

  /// 2026-07-06 12:00:00 UTC — a fixed, DST-free reference instant (the same instant as
  /// `SchedulingTestClock.mondayNoonBerlin`, read here as plain UTC noon).
  private let noon = SchedulingTestClock.mondayNoonBerlin

  private func everyTenMinutesRule() throws -> Calendar.RecurrenceRule {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(utc)
    return Calendar.RecurrenceRule(calendar: calendar, frequency: .minutely, interval: 10)
  }

  private func job(
    recurrence: RecurrenceEnvelope?,
    nextOccurrence: Date?,
    timezone: String = "UTC"
  ) -> ScheduledJob {
    ScheduledJob(
      id: 1,
      ownerChatID: 7,
      label: "standup",
      prompt: "post the standup summary",
      recurrence: recurrence,
      timezone: timezone,
      nextOccurrence: nextOccurrence,
      lastFiredAt: nil,
      status: .paused,
      sessionID: nil,
      createdTs: noon.addingTimeInterval(-86_400),
      updatedTs: noon
    )
  }

  private func envelope() throws -> RecurrenceEnvelope {
    RecurrenceEnvelope(
      schemaVersion: RecurrenceEnvelope.currentSchemaVersion,
      rule: try everyTenMinutesRule()
    )
  }

  @Test
  func resumeSkipsThePausedWindowButKeepsThePhase() throws {
    // given — stale stored next at noon, resumed 25 minutes later
    let paused = job(recurrence: try envelope(), nextOccurrence: noon)

    // when — anchor = the stale stored next; after = now (pause = "be quiet", never catch up)
    let resumed = policy.resumeOccurrence(for: paused, from: noon.addingTimeInterval(1_500))

    // then — next on the armed chain after the window: noon+30min
    #expect(resumed == noon.addingTimeInterval(1_800))
  }
}
