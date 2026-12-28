import Testing

@testable import ClawCore

@Suite
struct GroupNormalizationTests {
  private func groupMessage(
    messageID: Int64 = 500,
    threadID: Int64? = 77,
    hasSenderChat: Bool = false
  ) -> RawMessage {
    RawMessage(
      messageID: messageID,
      fromUserID: 42,
      chatID: -1_001_234,
      text: "@claw_bot ping",
      caption: nil,
      mediaKind: nil,
      chatKind: .supergroup,
      messageThreadID: threadID,
      replyToMessageID: 499,
      replyToUserID: 7,
      senderDisplayName: "Ada Lovelace",
      hasSenderChat: hasSenderChat,
      migratedToChatID: -1_009_999
    )
  }

  @Test
  func messageSentOnBehalfOfAChatIsDropped() {
    // given — an anonymous admin or channel post: the sender id identifies no human we can allow
    let raw = RawUpdate(
      updateID: 23,
      message: groupMessage(hasSenderChat: true),
      editedMessage: nil
    )

    // when
    let incoming = IncomingMessage.normalize(from: raw)

    // then
    #expect(incoming == nil)
  }
}
