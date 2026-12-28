import ClawCore
import Testing

@testable import ClawGateway

@Suite
struct AddressingResolverTests {
  private let identity = BotIdentity(id: 900, username: "claw_bot")

  private func groupMessage(text: String, isForwarded: Bool = false) -> IncomingMessage {
    IncomingMessage(
      updateID: 1,
      messageID: 1,
      userID: 7,
      chatID: -1_001,
      content: .text(text),
      isEdited: false,
      chatKind: .supergroup,
      chatTitle: "Test group",
      messageThreadID: 12,
      replyToMessageID: nil,
      replyToUserID: nil,
      senderDisplayName: "Attendee",
      isForwarded: isForwarded
    )
  }

  @Test
  func aForwardedCommandDoesNotAddressTheBot() {
    // given — someone shares a post that opens with a command this bot also has
    let message = groupMessage(text: "/new starts a fresh Claude Code session", isForwarded: true)

    // when / then
    #expect(AddressingResolver(identity: identity).isAddressed(message, mode: .group) == false)
  }

  @Test
  func withoutAnIdentityNoGroupMessageIsAddressed() {
    // given — `getMe` answered nothing, which the boot guard rejects; the resolver still fails shut
    let message = groupMessage(text: "@claw_bot hello")

    // when / then
    #expect(AddressingResolver(identity: nil).isAddressed(message, mode: .group) == false)
  }
}
