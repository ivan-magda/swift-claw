import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

/// `settled_at` freezes a bound run's evidence, so it may only be written where a later primary
/// fact is impossible. Terminal and settled are separate invariants: merging them on the paths
/// below would either lose a late fact or admit one against frozen evidence.
@Suite
struct SettlementBoundaryTests {
  @Test
  func bootReconciliationLeavesTheApprovalCrashWindowUnsettled() throws {
    // given — an approved-and-claimed run whose placeholder observation is still unresolved
    let env = try BoundRunEnvironment.make()
    let claimed = try env.claimedApprovalCrashWindow()

    // when — the orphan sweep fails it, then the claimed-window settlement resolves the placeholder
    _ = try env.runs.reconcileRunsAtBoot(
      now: env.now,
      degradationText: "unfinished",
      heartbeatNoticeChatID: nil
    )
    let beforeResolution = try #require(
      try TestLearningFixtures(writer: env.queue).settlement(runID: claimed.runID)
    )
    _ = try env.runs.settleClaimedApprovalAtBoot(
      runID: claimed.runID,
      observationMessageID: claimed.observationMessageID,
      observationContent: "the action may have run",
      noticeChatID: 777,
      noticeText: "notice",
      now: env.now
    )

    // then — the placeholder was a primary fact still owed, so only its resolution may settle
    #expect(beforeResolution.settledAt == nil)
    #expect(try env.settledAt(runID: claimed.runID) == env.now)
  }
}
