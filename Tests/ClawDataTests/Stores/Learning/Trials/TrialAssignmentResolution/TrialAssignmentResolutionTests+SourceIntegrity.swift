import ClawCore
import Foundation
import Testing

@testable import ClawData

extension TrialAssignmentResolutionTests {
  @Test(arguments: EvidenceReceiptCorruption.allCases)
  func evidenceReceiptCorruptionFailsBeforeAssignmentCacheRepair(
    _ corruption: EvidenceReceiptCorruption
  ) throws {
    // given
    let env = try trialEnvironment()
    let sealed = try env.sealedTrialEvidence()
    try env.apply(corruption, runID: sealed.runID)
    let cacheBefore = try env.assignmentCacheSnapshot(runID: sealed.runID)

    // when / then — removing receipt shape, canonical-payload, or digest validation admits the
    // matching corruption through both public readers.
    #expect {
      _ = try env.learning.evidence(runID: sealed.runID)
    } throws: { error in
      guard case StoreError.unexpected = error else {
        return false
      }
      return true
    }
    #expect {
      _ = try env.learning.recomputeAssignment(runID: sealed.runID, now: env.now)
    } throws: { error in
      guard case StoreError.unexpected = error else {
        return false
      }
      return true
    }
    #expect(try env.assignmentCacheSnapshot(runID: sealed.runID) == cacheBefore)
  }
}
