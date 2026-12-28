import Foundation
import Testing

@testable import ClawCore

@Suite
struct SessionKeyTests {
  @Test
  func theGeneralTopicHasItsOwnStableKeyThatNoThreadIDCanCollideWith() {
    // given / when — the General topic carries no message_thread_id
    let general = SessionKey.telegramTopic(chatID: -1_001_234, threadID: nil)

    // then — stable, chat-resolvable, thread-less, and distinct from every numeric topic
    #expect(general == "tg:topic:-1001234:general")
    #expect(general == SessionKey.telegramTopic(chatID: -1_001_234, threadID: nil))
    #expect(SessionKey.chatID(from: general) == -1_001_234)
    #expect(SessionKey.threadID(from: general) == nil)
    #expect(general != SessionKey.telegramTopic(chatID: -1_001_234, threadID: 0))
    #expect(general != SessionKey.telegramTopic(chatID: -1_001_234, threadID: 1))
  }
}
