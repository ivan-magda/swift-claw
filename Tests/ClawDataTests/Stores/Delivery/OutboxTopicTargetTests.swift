import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawData

/// An outbox row is stamped with its destination at enqueue, from the run itself. Nothing at
/// delivery time knows which topic asked — the dispatcher drains long after the router is gone,
/// and after a restart there is no router at all.
@Suite
struct OutboxTopicTargetTests {
  private struct Fixture {
    let outbox: OutboxStoreGRDB
    let runs: RunStoreGRDB
    let runID: Int64
  }

  private static let groupChatID: Int64 = -1_001
  private static let triggerMessageID: Int64 = 88

  private func fixture(
    sessionKey: String,
    chatID: Int64,
    telegramMessageID: Int64?
  ) throws -> Fixture {
    let queue = try TestDatabase.make()
    let claim = try SessionMessageStoreGRDB(writer: queue).claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: sessionKey,
        chatID: chatID,
        userID: 7,
        text: "what is the schedule",
        isEdited: false,
        telegramMessageID: telegramMessageID,
        journalAdmission: nil,
        ts: Date()
      )
    )
    let runs = RunStoreGRDB(writer: queue)
    let runID = try #require(claim.runID)
    _ = try #require(try runs.pickUp(runID: runID, now: Date()))
    return Fixture(
      outbox: OutboxStoreGRDB(writer: queue),
      runs: runs,
      runID: runID
    )
  }

  /// A crash notice is the one enqueue with no turn behind it: the boot sweep mints it from the
  /// run row alone, so a topic session's notice can only find its way home through the key.
  @Test
  func aTopicRunsBootNoticeLandsInItsTopic() throws {
    // given — a run left RUNNING in topic 5 by a crash, nothing delivered
    let fixture = try fixture(
      sessionKey: SessionKey.telegramTopic(chatID: Self.groupChatID, threadID: 5),
      chatID: Self.groupChatID,
      telegramMessageID: Self.triggerMessageID
    )

    // when
    let replies = try fixture.runs.reconcileRunsAtBoot(
      now: Date(),
      degradationText: "unfinished",
      heartbeatNoticeChatID: nil
    )

    // then — the notice targets the group, and its row carries the topic and the message that asked
    #expect(
      replies == [
        DegradationReply(chatID: Self.groupChatID, runID: fixture.runID, text: "unfinished"),
      ]
    )
    let row = try #require(try fixture.outbox.pendingOutbound().first)
    #expect(
      row.target
        == DeliveryTarget(
          chatID: Self.groupChatID,
          messageThreadID: 5,
          replyToMessageID: Self.triggerMessageID
        )
    )
  }
}
