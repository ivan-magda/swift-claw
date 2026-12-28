import ClawCore
import Foundation
import Testing

@testable import ClawData

/// Sealing is the one transaction that turns a settled run into evidence. It is idempotent, it
/// reads the surface the run froze at pickup rather than today's, and it refuses every run whose
/// primary facts are not final.
@Suite
struct EvidenceSealingTests {
  @Test
  func aStaleEpochClaimWritesAContentFreeTombstone() throws {
    // given — the job moved to a later epoch after this run fired
    let env = try BoundRunEnvironment.make()
    let runID = try env.settledBoundRun()
    try env.advanceJobEpoch()

    // when
    let first = try env.learning.sealEvidence(runID: runID, now: env.now)
    let second = try env.learning.sealEvidence(runID: runID, now: env.now)

    // then — the run is closed once and its evidence never rejoins the loop
    #expect(first == .excluded(.staleEpoch))
    #expect(second == .alreadySealed)
    #expect(try #require(try env.learning.evidence(runID: runID)).payload == nil)
  }
}
