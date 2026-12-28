import ClawCore
import ClawTestSupport
import Foundation
import GRDB

@testable import ClawData

struct FeedbackStoreEnvironment {
  let base: BoundRunEnvironment
  let state: JobLearningState

  var queue: any DatabaseWriter {
    base.queue
  }

  var learning: ScheduledLearningStoreGRDB {
    base.learning
  }

  var jobID: Int64 {
    base.jobID
  }

  var now: Date {
    base.now
  }

  static func make() throws -> FeedbackStoreEnvironment {
    let base = try BoundRunEnvironment.make()
    let state = try TestLearningFixtures(writer: base.queue).seedArmedJob(
      jobID: base.jobID,
      now: base.now
    )
    return FeedbackStoreEnvironment(base: base, state: state)
  }

  func target(
    nonce: String,
    signal: OwnerSignal,
    subject: String,
    kind: FeedbackSubjectKind = .run,
    expiresAt: Date? = nil
  ) -> NewFeedbackTarget {
    NewFeedbackTarget(
      nonce: nonce,
      jobID: jobID,
      epoch: state.epoch,
      subjectKind: kind,
      subjectDigest: subject,
      allowedActions: [signal],
      ownerUserID: 42,
      chatID: 42,
      expiresAt: expiresAt ?? now.addingTimeInterval(3_600)
    )
  }

  func tap(target: NewFeedbackTarget, signal: OwnerSignal, updateID: Int64 = 1) -> FeedbackTap {
    FeedbackTap(
      nonce: target.nonce,
      signal: signal,
      ownerUserID: target.ownerUserID,
      chatID: target.chatID,
      transportUpdateID: updateID
    )
  }

  func seedTargets(_ targets: [NewFeedbackTarget], chunks: [LearningNoticeChunk]) throws {
    try TestLearningFixtures(writer: queue).seedTargets(targets)
    for chunk in chunks {
      let deliveryKey = OutboxDedupKey.make(
        subjectDigest: chunk.subjectDigest,
        ordinal: chunk.ordinal
      )
      try OutboxFixture.seedNotice(in: queue, chunk: chunk, deliveryKey: deliveryKey, now: now)
    }
  }

  func consume(_ tap: FeedbackTap, now: Date? = nil) throws(StoreError) -> FeedbackOutcome {
    try learning.consumeAndAppendEvent(tap, now: now ?? self.now)
  }

  func challengePrompt(_ target: NewFeedbackTarget) -> [LearningNoticeChunk] {
    let payload = "Reply with the correction."
    return [
      LearningNoticeChunk(
        subjectDigest: FeedbackChallengeDeliveryIdentity.digest(targetNonce: target.nonce),
        ordinal: 0,
        chatID: target.chatID,
        payload: payload,
        payloadHash: ContentHash.fnv1a(payload)
      ),
    ]
  }

  func openChallenge(
    _ target: NewFeedbackTarget,
    updateID: Int64 = 1
  ) throws(StoreError) -> FeedbackOutcome {
    try learning.consumeAndOpenChallenge(
      tap(target: target, signal: target.allowedActions[0], updateID: updateID),
      prompt: challengePrompt(target),
      now: now
    )
  }

  func setEpoch(_ epoch: Int64) throws {
    try queue.write { db in
      try db.execute(
        sql: "UPDATE job_learning_state SET learning_epoch = ? WHERE job_id = ?",
        arguments: [epoch, jobID]
      )
    }
  }

  func feedbackRevision() throws -> Int64 {
    try queue.read { db in
      try Int64.fetchOne(
        db,
        sql: "SELECT feedback_revision FROM job_learning_state WHERE job_id = ?",
        arguments: [jobID]
      ) ?? -1
    }
  }

  func eventCount() throws -> Int {
    try rowCount(table: "feedback_events")
  }

  func rowCount(table: String) throws -> Int {
    try queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1
    }
  }
}
