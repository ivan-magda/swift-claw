import ClawCore
import Testing

@testable import ClawGateway

@Suite
struct AccessControlTests {
  @Test(
    "the chat-mode decision table",
    arguments: [
      (
        kind: ChatKind.private,
        chatID: (42 as Int64),
        userID: (42 as Int64),
        expected: AccessDecision.allowed(.direct)
      ),
      (kind: .private, chatID: 7, userID: 7, expected: .denied(.privateStranger)),
      (kind: .supergroup, chatID: -100, userID: 7, expected: .allowed(.group)),
      (kind: .group, chatID: -100, userID: 7, expected: .allowed(.group)),
      (kind: .supergroup, chatID: -200, userID: 42, expected: .denied(.unlistedChat)),
      (kind: .channel, chatID: -100, userID: 42, expected: .denied(.unlistedChat)),
      (kind: .other("gigagroup"), chatID: -100, userID: 42, expected: .denied(.unlistedChat)),
    ]
  )
  func chatModeDecisionTable(
    kind: ChatKind,
    chatID: Int64,
    userID: Int64,
    expected: AccessDecision
  ) {
    // given
    let access = AccessControl(allowlist: StubAllowlist(allowed: [42]), groupChats: [-100])

    // when
    let decision = access.decide(chatKind: kind, chatID: chatID, userID: userID)

    // then
    #expect(decision == expected)
  }

  @Test
  func aStoreErrorInAPrivateChatFailsClosed() {
    // given
    let access = AccessControl(allowlist: ThrowingAllowlist(), groupChats: [-100])

    // then
    #expect(access.decide(chatKind: .private, chatID: 42, userID: 42) == .denied(.privateStranger))
  }
}
