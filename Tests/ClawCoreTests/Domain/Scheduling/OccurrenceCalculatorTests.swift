import ClawTestSupport
import Foundation
import Testing

@testable import ClawCore

@Suite
struct OccurrenceCalculatorTests {
  private let calculator = OccurrenceCalculator()
  private let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt
  private let utcZone = TimeZone.gmt

  private func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utcZone
    let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
    guard let date = calendar.date(from: components) else {
      Issue.record("bad fixture: \(components)")
      return Date(timeIntervalSince1970: 0)
    }
    return date
  }

  private func dailyTwoThirtyRule() -> Calendar.RecurrenceRule {
    SchedulingRuleFixtures.dailyAt(hour: 2, minute: 30, zone: utcZone)
  }

  @Test
  func nonexistentLocalTimeResolvesForwardAndRecoversNextDay() {
    // given — 02:30 does not exist on 2026-03-29 in Berlin (02:00 jumps to 03:00)
    let anchor = utcDate(2026, 3, 27, 12, 0)

    // when
    let occurrences = calculator.occurrences(
      rule: dailyTwoThirtyRule(),
      timezone: berlin,
      anchor: anchor,
      after: utcDate(2026, 3, 28, 12, 0),
      limit: 2
    )

    // then — resolved to the platform's next valid instant (03:30 local), never dropped
    // (spec §6); the following day is back at the nominal local 02:30
    #expect(occurrences == [utcDate(2026, 3, 29, 1, 30), utcDate(2026, 3, 30, 0, 30)])
  }

  @Test
  func occurrencesAreStrictlyAfterTheQueryInstant() {
    // given — recurrences(of:) includes the anchor itself; `after` must exclude it
    let anchor = utcDate(2026, 7, 6, 10, 7)

    // when
    let occurrences = calculator.occurrences(
      rule: SchedulingRuleFixtures.everyNMinutes(30, zone: utcZone),
      timezone: berlin,
      anchor: anchor,
      after: anchor,
      limit: 1
    )

    // then
    #expect(occurrences == [utcDate(2026, 7, 6, 10, 37)])
  }

  @Test
  func ambiguousLocalTimeYieldsExactlyOneInstant() {
    // given — 02:30 occurs twice on 2026-10-25 in Berlin (03:00 CEST falls back to 02:00 CET)
    let anchor = utcDate(2026, 10, 23, 12, 0)

    // when
    let occurrences = calculator.occurrences(
      rule: dailyTwoThirtyRule(),
      timezone: berlin,
      anchor: anchor,
      after: utcDate(2026, 10, 24, 12, 0),
      limit: 2
    )

    // then — one resolved UTC instant per local day; the claim keys on it, so one fire (§6)
    #expect(occurrences == [utcDate(2026, 10, 25, 0, 30), utcDate(2026, 10, 26, 1, 30)])
  }
}
