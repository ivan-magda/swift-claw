import Testing

@testable import ClawCore

@Suite
struct CommandTests {
  @Test(arguments: [nil, "another_bot"] as [String?])
  func botSuffixRequiresKnownMatchingUsername(username: String?) {
    // given
    let text = "/new@claw_bot"

    // when
    let command = Command.parse(text, botUsername: username)

    // then
    #expect(command == .plain(text))
  }
}
