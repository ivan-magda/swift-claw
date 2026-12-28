import ClawHTTP
import Testing

@testable import ClawTelegram

@Suite
struct RuntimeHTTPClientsTests {
  @Test
  func telegramFollowsRedirectsWhileLLMAndToolAreProtected() {
    // given
    let roles: [RuntimeHTTPClientRole] = [.telegram, .llm, .tool]

    // when
    let profiles = roles.map(\.egressProfile)

    // then
    #expect(profiles == [.redirectFollowing, .protectedEgress, .protectedEgress])
  }
}
