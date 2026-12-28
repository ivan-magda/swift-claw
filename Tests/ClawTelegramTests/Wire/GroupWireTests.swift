import ClawCore
import Foundation
import Testing

@testable import ClawTelegram

@Suite
struct GroupWireTests {
  private let decoder = JSONDecoder()

  private func rawMessage(_ json: String) throws -> RawMessage {
    let update = try decoder.decode(TUpdate.self, from: Data(json.utf8))
    return try #require(update.toRawUpdate().message)
  }

  @Test
  func forumTopicMessageCarriesItsChatKindThreadAndAuthor() throws {
    // given — a message posted in a forum supergroup topic, replying to another attendee
    let json = """
      {
        "update_id": 20,
        "message": {
          "message_id": 500,
          "message_thread_id": 77,
          "from": {"id": 42, "is_bot": false, "first_name": "Ada", "last_name": "Lovelace"},
          "chat": {"id": -1001234, "type": "supergroup", "is_forum": true},
          "reply_to_message": {
            "message_id": 499,
            "from": {"id": 7, "is_bot": true, "username": "claw_bot"}
          },
          "text": "@claw_bot what is the schedule?"
        }
      }
      """

    // when
    let raw = try rawMessage(json)

    // then
    #expect(raw.chatKind == .supergroup)
    #expect(raw.messageThreadID == 77)
    #expect(raw.replyToMessageID == 499)
    #expect(raw.replyToUserID == 7)
    #expect(raw.senderDisplayName == "Ada Lovelace")
    #expect(raw.hasSenderChat == false)
    #expect(raw.migratedToChatID == nil)
  }

  @Test
  func unknownChatTypeDoesNotDecodeAsPrivate() throws {
    // given — a chat type introduced after this build
    let json = """
      {
        "update_id": 21,
        "message": {
          "message_id": 501,
          "from": {"id": 42},
          "chat": {"id": -100999, "type": "hyperforum"},
          "text": "hi"
        }
      }
      """

    // when
    let raw = try rawMessage(json)

    // then
    #expect(raw.chatKind == .other("hyperforum"))
  }

  @Test
  func anonymousAdminMessageCarriesItsSenderChat() throws {
    // given — a message sent on behalf of the group, with no usable human sender
    let json = """
      {
        "update_id": 24,
        "message": {
          "message_id": 504,
          "from": {"id": 1087968824, "is_bot": true, "username": "GroupAnonymousBot"},
          "sender_chat": {"id": -1001234, "type": "supergroup"},
          "chat": {"id": -1001234, "type": "supergroup"},
          "text": "announcement"
        }
      }
      """

    // when
    let raw = try rawMessage(json)

    // then
    #expect(raw.hasSenderChat)
  }
}
