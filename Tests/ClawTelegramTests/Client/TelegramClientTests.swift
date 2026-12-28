import ClawTestSupport
import Foundation
import Testing

@testable import ClawCore
@testable import ClawTelegram

/// Simulates a transport error whose description echoes the request URL (which carries the token).
struct URLEchoingExecutor: HTTPExecuting {
  struct URLEchoError: Error, CustomStringConvertible {
    let url: String

    var description: String {
      "connection failed for \(url)"
    }
  }

  func execute(_ request: HTTPRequest) async throws -> HTTPResult {
    throw URLEchoError(url: request.url)
  }
}

private func client(status: Int, json: String) -> TelegramClient {
  TelegramClient(
    token: "T",
    http: RecordingHTTPExecutor(
      cannedResult: HTTPResult(statusCode: status, headers: [:], body: Data(json.utf8))
    ),
    baseURL: "https://example.test"
  )
}

@Suite
struct TelegramClientTests {
  struct HTTPErrorCase: Sendable {
    let status: Int
    let json: String
    let expected: TelegramError
  }

  @Test(arguments: [
    HTTPErrorCase(
      status: 409,
      json: #"""
        {"ok":false,"error_code":409,\#
        "description":"Conflict: terminated by other getUpdates request"}
        """#,
      expected: TelegramError.conflict409(
        description: "Conflict: terminated by other getUpdates request"
      )
    ),
    HTTPErrorCase(
      status: 429,
      json: #"""
        {"ok":false,"error_code":429,"description":"Too Many Requests",\#
        "parameters":{"retry_after":7}}
        """#,
      expected: TelegramError.floodControl(retryAfter: 7)
    ),
    HTTPErrorCase(
      status: 400,
      json: #"{"ok":false,"error_code":400,"description":"Bad Request"}"#,
      expected: TelegramError.apiError(code: 400, description: "Bad Request")
    ),
  ])
  func mapsHTTPStatusToTelegramError(_ errorCase: HTTPErrorCase) async throws {
    // given
    let telegram = client(status: errorCase.status, json: errorCase.json)

    // then
    await #expect(throws: errorCase.expected) {
      _ = try await telegram.getMe()
    }
  }

  @Test
  func transportErrorRedactsTheBotToken() async throws {
    // given: the token is in the request URL; a transport error echoing the URL must NOT leak it
    let telegram = TelegramClient(
      token: "SECRET-123:abc",
      http: URLEchoingExecutor(),
      baseURL: "https://example.test"
    )

    // when
    var thrownMessage: String?
    await #expect {
      _ = try await telegram.getMe()
    } throws: { error in
      guard case TelegramError.transport(let message) = error else {
        return false
      }
      thrownMessage = message
      return true
    }

    // then
    let message = try #require(thrownMessage)
    #expect(message.contains("SECRET-123:abc") == false)
    #expect(message.contains(SecretRedactor.replacement))
  }

  @Test
  func getUpdatesPutsNonNilOffsetOnTheWire() async throws {
    // given
    let http = RecordingHTTPExecutor(
      cannedResult: HTTPResult(
        statusCode: 200,
        headers: [:],
        body: Data(#"{"ok":true,"result":[]}"#.utf8)
      )
    )
    let telegram = TelegramClient(token: "T", http: http, baseURL: "https://example.test")

    // when
    _ = try await telegram.getUpdates(offset: 500, timeout: 30, allowedUpdates: ["message"])

    // then — the concrete offset (and allowed_updates) ride in the POST body
    let call = try #require(await http.requests.first)
    let bodyData = try #require(call.body)
    let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
    #expect(call.url == "https://example.test/botT/getUpdates")
    #expect(body["offset"] as? Int == 500)
    #expect(body["timeout"] as? Int == 30)
    #expect(body["allowed_updates"] as? [String] == ["message"])
  }
}
