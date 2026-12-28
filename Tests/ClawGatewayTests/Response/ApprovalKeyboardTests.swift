import Testing

@testable import ClawGateway

@Suite
struct ApprovalKeyboardTests {
  private static let malformedCallbacks: [String] = [
    "",  // empty
    "apr:",  // no nonce, no verdict
    "apr:nonce",  // two parts
    "apr:nonce:y:extra",  // four parts
    "xyz:nonce:y",  // wrong prefix
    "nonce:y",  // missing prefix entirely
    "apr::y",  // empty nonce
    "apr:nonce:Y",  // wrong-case verdict
    "apr:nonce:yes",  // verbose verdict
    "apr:nonce:z",  // unknown verdict
    "apr:no:nce:y",  // a colon inside the nonce region — never valid base64url
  ]

  @Test(arguments: malformedCallbacks)
  func parseStrictlyRejectsMalformedData(_ callbackData: String) {
    // given / when / then — anything not "apr:<nonce>:y|n" is dropped before the §6.2 auth chain
    #expect(ApprovalKeyboard.parse(callbackData) == nil)
  }
}
