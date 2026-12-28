import ClawCore
import ClawTestSupport
import Foundation
import GRDB

@testable import ClawData

extension BoundRunEnvironment {
  func runFeedbackTarget(runID: Int64, signal: OwnerSignal) -> NewFeedbackTarget {
    NewFeedbackTarget(
      nonce: "run-\(runID)-\(signal.rawValue)",
      jobID: jobID,
      epoch: LearningEpoch(1),
      subjectKind: .run,
      subjectDigest: String(runID),
      allowedActions: [signal],
      ownerUserID: 42,
      chatID: 777,
      expiresAt: now.addingTimeInterval(3_600)
    )
  }

  func feedbackTap(_ target: NewFeedbackTarget, updateID: Int64) -> FeedbackTap {
    FeedbackTap(
      nonce: target.nonce,
      signal: target.allowedActions[0],
      ownerUserID: target.ownerUserID,
      chatID: target.chatID,
      transportUpdateID: updateID
    )
  }

  func recordRunFeedback(runID: Int64, signal: OwnerSignal, updateID: Int64) throws {
    let target = runFeedbackTarget(runID: runID, signal: signal)
    try TestLearningFixtures(writer: queue).seedTargets([target])
    guard case .recorded = try learning.consumeAndAppendEvent(
      feedbackTap(target, updateID: updateID),
      now: now.addingTimeInterval(1)
    )
    else {
      throw StoreError.unexpected("fixture feedback was not recorded")
    }
  }
}
