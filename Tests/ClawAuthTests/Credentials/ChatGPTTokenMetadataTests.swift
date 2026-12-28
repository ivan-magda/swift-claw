import Foundation
import Testing

@testable import ClawAuth

/// The nested claim the vendor carries the account under. Spelled out here rather than imported
/// from the source under test, so a silent rename of the production claim name fails these tests
/// instead of moving with them.
private let accountClaimName = "https://api.openai.com/auth"

/// Builds JWT-shaped strings from claim payloads. Signatures are never verified by the parser under
/// test, so the third segment is arbitrary text rather than a real MAC. Module-scoped, so the suites
/// that need a token with a given claim share one notion of what a token looks like.
enum TokenBuilder {
  static func segment(_ json: String) -> String {
    base64URL(Data(json.utf8))
  }

  static func base64URL(_ data: Data) -> String {
    standardBase64(data).replacingOccurrences(of: "+", with: "-").replacingOccurrences(
      of: "/",
      with: "_"
    )
  }

  /// Unpadded base64 in the *standard* alphabet, which differs from base64url only in the two
  /// URL-unsafe characters. Padding is dropped so the two forms differ in nothing else.
  static func standardBase64(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "=", with: "")
  }

  static func token(payload: String) -> String {
    "\(segment(#"{"alg":"none"}"#)).\(segment(payload)).signature-not-verified"
  }
}

@Suite
struct ChatGPTTokenMetadataTests {
  @Test(arguments: [
    "acct with space",
    "acct\\twith-tab",
    "acct\\nwith-newline",
    "acct\\u0000with-nul",
    "acct\\u001b[31m",
    "acct-é-non-ascii",
    " leading-space",
    "trailing-space ",
  ])
  func extractOmitsAnAccountIDThatCannotSafelyBecomeAHeaderValue(accountID: String) {
    // given
    let token = TokenBuilder.token(
      payload: #"{"\#(accountClaimName)":{"chatgpt_account_id":"\#(accountID)"}}"#
    )

    // when
    let metadata = ChatGPTTokenMetadata.extract(accessToken: token)

    // then
    #expect(metadata.accountID == nil)
  }
}
