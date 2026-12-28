import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct PromotionReplyTests {
  @Test
  func lateOutboxFailureRollsBackTargetAndUpdateClaim() throws {
    // given
    let env = try BoundRunEnvironment.promotionEnvironment()
    _ = try env.positiveTrialRun()
    _ = try env.positiveTrialRun()
    let promotion = try env.promoteTrial()
    let target = env.promotionReplyTarget(promotion)
    let chunks = env.promotionReplyChunks(target)
    try env.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER fail_promotion_reply BEFORE INSERT ON outbound_deliveries
          WHEN NEW.step_index = 1 BEGIN SELECT RAISE(ABORT, 'outbox failure'); END
          """
      )
    }

    // when
    #expect(throws: StoreError.self) {
      try env.learning.commitPromotionReply(
        updateID: 952,
        target: target,
        chunks: chunks,
        now: env.now
      )
    }
    try env.queue.write { db in
      try db.execute(sql: "DROP TRIGGER fail_promotion_reply")
    }
    let retry = try env.learning.commitPromotionReply(
      updateID: 952,
      target: target,
      chunks: chunks,
      now: env.now
    )

    // then
    #expect(retry == .committed)
  }
}

// MARK: - Promotion Reply Fixtures

private extension BoundRunEnvironment {
  func promotionReplyTarget(_ promotion: DecisionReceipt) -> NewFeedbackTarget {
    NewFeedbackTarget(
      nonce: "promotion-reply",
      jobID: jobID,
      epoch: promotion.inputs.identity.epoch,
      subjectKind: .promotion,
      subjectDigest: promotion.promotionSubject,
      allowedActions: [.promotionRollback],
      ownerUserID: 42,
      chatID: 777,
      expiresAt: now.addingTimeInterval(3_600)
    )
  }

  func promotionReplyChunks(_ target: NewFeedbackTarget) -> [LearningNoticeChunk] {
    let markup = FeedbackKeyboard.markup(rows: [
      [FeedbackKeyboard.Button(text: "Rollback", nonce: target.nonce, action: .promotionRollback)],
    ])
    return ["Current learned set", "Current promotion"].enumerated().map { index, payload in
      LearningNoticeChunk(
        subjectDigest: SHA256Digest.hex("promotion reply"),
        ordinal: index,
        chatID: 777,
        payload: payload,
        payloadHash: ContentHash.fnv1a(payload),
        replyMarkup: index == 1 ? markup : nil
      )
    }
  }
}
