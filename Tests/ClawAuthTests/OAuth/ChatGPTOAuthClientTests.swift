import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawAuth

/// The shared scripted values for both ChatGPT OAuth suites: the wire client's and the device
/// coordinator's. Module-scoped rather than file-private, so the two suites cannot drift into
/// disagreeing about what a well-formed device code or grant looks like.
enum OAuthFixture {
  static let deviceAuthID = "device-auth-id-1"
  static let userCode = "ABCD-1234"
  static let accessToken = "access-token-value"
  static let refreshToken = "refresh-token-value"

  /// The one wall date every expiry expectation is measured from. Fixed, so a test can name the
  /// exact instant a token expires at instead of a tolerance around the process clock.
  static let wallNow = Date(timeIntervalSince1970: 1_800_000_000)

  static let device = ChatGPTDeviceCode(
    deviceAuthID: deviceAuthID,
    userCode: userCode,
    pollInterval: .seconds(5)
  )

  static func client(_ http: any HTTPExecuting) -> ChatGPTOAuthClient {
    ChatGPTOAuthClient(http: http) {
      wallNow
    }
  }

  static func result(
    _ statusCode: Int,
    _ body: String,
    headers: [String: String] = [:]
  ) -> HTTPResult {
    HTTPResult(statusCode: statusCode, headers: headers, body: Data(body.utf8))
  }

  static func executor(_ url: String, _ result: HTTPResult) -> RecordingHTTPExecutor {
    RecordingHTTPExecutor(responses: [url: result])
  }
}

/// Case matchers for the failures whose detail text is composed at runtime and so cannot be
/// written into an equality expectation.
extension ChatGPTOAuthFailure {
  var isMalformed: Bool {
    guard case .malformedResponse = self else {
      return false
    }
    return true
  }

  var isGrantRejected: Bool {
    guard case .grantRejected = self else {
      return false
    }
    return true
  }

  var isTransport: Bool {
    guard case .transport = self else {
      return false
    }
    return true
  }

  var detail: String? {
    switch self {
    case .malformedResponse(let detail), .grantRejected(let detail), .transport(let detail):
      return detail
    case .throttled, .deadlineExceeded:
      return nil
    }
  }
}

// MARK: - Request Body Inspection

private extension RecordedHTTPRequest {
  /// The bytes this request actually carried, read back as the text they were built from.
  var bodyText: String? {
    body.flatMap { bytes in
      String(bytes: bytes, encoding: .utf8)
    }
  }
}

@Suite
struct ChatGPTOAuthClientTests {
  // MARK: - Poll: Status Rules

  @Test(arguments: [403, 404])
  func pollTreatsForbiddenAndNotFoundAsStillPending(statusCode: Int) async throws {
    // given
    let http = OAuthFixture.executor(
      ChatGPTProviderMetadata.devicePollURL,
      OAuthFixture.result(statusCode, #"{"error":"authorization_pending"}"#)
    )

    // when
    let result = try await OAuthFixture.client(http).pollOnce(
      device: OAuthFixture.device,
      timeout: .seconds(30)
    )

    // then
    #expect(result == .pending)
  }

  @Test
  func aRemoteDiagnosticIsSanitizedAndRedactedBeforeItCanBeShown() async throws {
    // given
    // Remote text that repaints the terminal it lands on and quotes the credential back at us.
    let hostile = "\u{1b}[31mdenied\u{1b}[0m for \(OAuthFixture.refreshToken)\nline two"
    let http = OAuthFixture.executor(
      ChatGPTProviderMetadata.tokenURL,
      OAuthFixture.result(400, hostile)
    )

    // when
    let failure = await #expect(throws: ChatGPTOAuthFailure.self) {
      try await OAuthFixture.client(http).refresh(
        refreshToken: OAuthFixture.refreshToken,
        timeout: .seconds(30)
      )
    }

    // then
    let detail = try #require(failure?.detail)
    #expect(detail.contains(OAuthFixture.refreshToken) == false)
    #expect(detail.contains("\u{1b}") == false)
    #expect(detail.contains("\n") == false)
    #expect(detail.contains("denied"))
  }

  @Test
  func aPollDiagnosticNeverQuotesTheSubmittedIdentifiersBack() async throws {
    // given — a body that echoes both submitted values, either of which a diagnostic must scrub
    let http = OAuthFixture.executor(
      ChatGPTProviderMetadata.devicePollURL,
      OAuthFixture.result(
        400,
        "unknown device \(OAuthFixture.deviceAuthID) with code \(OAuthFixture.userCode) rejected"
      )
    )

    // when
    let failure = await #expect(throws: ChatGPTOAuthFailure.self) {
      try await OAuthFixture.client(http).pollOnce(
        device: OAuthFixture.device,
        timeout: .seconds(30)
      )
    }

    // then
    let detail = try #require(failure?.detail)
    #expect(detail.contains(OAuthFixture.deviceAuthID) == false)
    #expect(detail.contains(OAuthFixture.userCode) == false)
    #expect(detail.contains("rejected"))
  }
}
