import Testing

@testable import ClawCore

@Suite
struct AttemptOutputLimiterTests {
  /// Field-local high waters prevent a shrinking visible field from funding a growing tool field.
  /// This kills a whole-snapshot `max(previousTotal, newTotal)` implementation.
  @Test
  func shrinkingVisibleTextCannotRefundGrowingToolArgumentsInTheSameRound() throws {
    // given
    let limiter = AttemptOutputLimiter(
      limits: AttemptOutputLimits(maximumUTF8Bytes: 12, maximumGraphemes: 12)
    )
    let round = limiter.beginRound()
    try round.observe(fields: [AttemptOutputField(key: "visible", value: "1234567890")])

    // when
    #expect(throws: ProviderError.localOutputLimit) {
      try round.observe(fields: [
        AttemptOutputField(key: "visible", value: "1"),
        AttemptOutputField(key: "arguments", value: "abcdefghij"),
      ])
    }

    // then
    #expect(
      limiter.counts == AttemptOutputCounts(utf8Bytes: 20, graphemes: 20, limitExceeded: true)
    )
  }
}
