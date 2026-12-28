import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

extension TrialAssignmentResolutionTests {
  @Test
  func evaluationAndFeedbackWritersConvergeInBothCommitOrders() throws {
    // given
    let evaluationFirst = try trialEnvironment()
    let firstEvidence = try evaluationFirst.sealedTrialEvidence()
    let firstOperation = try evaluationFirst.startedOperation(
      evaluationFirst.evaluatorKey(for: firstEvidence)
    )
    _ = try evaluationFirst.learning.finishOperation(
      evaluationFirst.result(for: firstOperation.id),
      now: evaluationFirst.now
    )
    try evaluationFirst.recordRunFeedback(
      runID: firstEvidence.runID,
      signal: .resultNotUseful,
      updateID: 9
    )

    let feedbackFirst = try trialEnvironment()
    let secondEvidence = try feedbackFirst.sealedTrialEvidence()
    try feedbackFirst.recordRunFeedback(
      runID: secondEvidence.runID,
      signal: .resultNotUseful,
      updateID: 10
    )
    let secondOperation = try feedbackFirst.startedOperation(
      feedbackFirst.evaluatorKey(for: secondEvidence)
    )

    // when
    _ = try feedbackFirst.learning.finishOperation(
      feedbackFirst.result(for: secondOperation.id),
      now: feedbackFirst.now
    )
    let first = try #require(try evaluationFirst.assignment(runID: firstEvidence.runID))
    let second = try #require(try feedbackFirst.assignment(runID: secondEvidence.runID))

    // then — projecting outside either writer makes the last commit order observable.
    #expect(first.resolvedEvidence?.outcome == .negative)
    #expect(second.resolvedEvidence?.outcome == .negative)
    #expect(first.resolvedEvidence?.issueCodes == second.resolvedEvidence?.issueCodes)
    #expect(
      first.resolvedEvidence?.evaluationRequired == second.resolvedEvidence?.evaluationRequired
    )
    #expect(first.resolvedEvidence?.effectiveFeedbackRevision == FeedbackRevision(1))
    #expect(second.resolvedEvidence?.effectiveFeedbackRevision == FeedbackRevision(1))
  }
}
