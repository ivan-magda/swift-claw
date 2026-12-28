import ClawCore
import Foundation
import Testing

@testable import ClawData

@Suite
struct RetentionTests {
  @Test
  func liveTrialAndPromotionRetainSources() throws {
    // given
    let env = try BoundRunEnvironment.promotionEnvironment()
    let trial = try #require(try env.learning.openTrial(jobID: env.jobID))
    let candidate = try #require(try env.learning.candidateArtifact(digest: trial.candidateDigest))
    let first = try env.positiveTrialRun()
    _ = try env.positiveTrialRun()
    let old = env.now.addingTimeInterval(120 * 86_400)

    // when
    _ = try env.learning.sweepRetention(now: old)

    // then
    for source in candidate.manifest.evidence {
      #expect(try env.learning.evidence(runID: source.runID)?.payload != nil)
    }
    #expect(try env.learning.openTrial(jobID: env.jobID) != nil)

    // when
    let promotion = try env.promoteTrial()
    _ = try env.learning.sweepRetention(now: old)

    // then
    #expect(try env.learning.currentPromotion(jobID: env.jobID) == promotion)
    #expect(try env.learning.evidence(runID: first)?.payload != nil)
    #expect(try env.learning.lessonSet(jobID: env.jobID, digest: trial.baseDigest) != nil)
    #expect(try env.learning.candidateArtifact(digest: trial.candidateDigest) == candidate)
  }

  @Test
  func unfinishedOperationRetainsEvidence() throws {
    // given
    let env = try BoundRunEnvironment.make()
    let evidence = try env.sealedEvidence()
    let operation = try env.startedOperation(env.evaluatorKey(for: evidence))

    // when
    _ = try env.learning.sweepRetention(now: env.now.addingTimeInterval(120 * 86_400))
    let recorded = try env.learning.finishOperation(
      env.result(for: operation.id, evaluation: env.verdict(outcome: .noIssue, issueCodes: [])),
      now: env.now.addingTimeInterval(120 * 86_400)
    )

    // then
    #expect(recorded)
    #expect(try env.learning.evaluation(runID: evidence.runID) != nil)
  }
}
