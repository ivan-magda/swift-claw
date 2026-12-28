import ClawCore
import ClawTelegram
import ClawTestSupport
import Foundation
import Testing

@Suite
struct GroupMembershipCheckingTests {
  struct MembershipCase: Sendable {
    let status: ChatMembershipStatus
    let presenceJSON: String
    let expected: Bool
  }

  @Test(arguments: [
    MembershipCase(status: .creator, presenceJSON: "", expected: true),
    MembershipCase(status: .administrator, presenceJSON: "", expected: true),
    MembershipCase(status: .member, presenceJSON: "", expected: true),
    MembershipCase(status: .restricted, presenceJSON: #", "is_member": true"#, expected: true),
    MembershipCase(status: .restricted, presenceJSON: #", "is_member": false"#, expected: false),
    MembershipCase(status: .restricted, presenceJSON: "", expected: false),
    MembershipCase(status: .left, presenceJSON: "", expected: false),
    MembershipCase(status: .kicked, presenceJSON: "", expected: false),
    MembershipCase(status: .other("future_member"), presenceJSON: "", expected: false),
  ])
  func currentMembershipRequiresRecognizedStatusAndPresence(
    _ testCase: MembershipCase
  ) async throws {
    // given
    let json = Self.memberJSON(status: testCase.status, presenceJSON: testCase.presenceJSON)
    let checker = makeClient(json: json)

    // when
    let isMember = try await checker.isCurrentMember(chatID: -100_123, userID: 42)

    // then
    #expect(isMember == testCase.expected)
  }

  @Test
  func anotherUsersMembershipDoesNotAuthorizeTheRequester() async throws {
    // given
    let checker = makeClient(json: Self.memberJSON(status: .member, userID: 99))

    // when
    let isMember = try await checker.isCurrentMember(chatID: -100_123, userID: 42)

    // then
    #expect(!isMember)
  }
}

// MARK: - Fixtures

private extension GroupMembershipCheckingTests {
  static func memberJSON(
    status: ChatMembershipStatus,
    userID: Int64 = 42,
    presenceJSON: String = ""
  ) -> String {
    """
    {"status":"\(status.apiValue)",
     "user":{"id":\(userID),"is_bot":false,"first_name":"Ada"}\(presenceJSON)}
    """
  }

  static func response(_ member: String) -> HTTPResult {
    HTTPResult(statusCode: 200, headers: [:], body: Data(#"{"ok":true,"result":\#(member)}"#.utf8))
  }

  func makeClient(json: String) -> TelegramClient {
    TelegramClient(
      token: "T",
      http: RecordingHTTPExecutor(cannedResult: Self.response(json))
    )
  }
}
