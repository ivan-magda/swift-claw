import ClawTestSupport
import Foundation
import Testing

@testable import ClawCore
@testable import ClawTelegram

@Suite
struct CallbackMethodsTests {
  private static let okBool = HTTPResult(
    statusCode: 200,
    headers: [:],
    body: Data(#"{"ok":true,"result":true}"#.utf8)
  )

  private func makeClient(
    result: HTTPResult
  ) -> (
    client: TelegramClient,
    http: RecordingHTTPExecutor
  ) {
    let http = RecordingHTTPExecutor(cannedResult: result)
    let client = TelegramClient(token: "T", http: http, baseURL: "https://example.test")
    return (client, http)
  }

  private func bodyObject(_ data: Data?) throws -> [String: Any] {
    let data = try #require(data)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  @Test
  func editMessageReplyMarkupWithNilRemovesTheKeyboard() async throws {
    // given
    let harness = makeClient(result: Self.okBool)

    // when — button disarm: nil markup omits reply_markup, telling Telegram to drop the keyboard
    try await harness.client.editMessageReplyMarkup(chatID: 7, messageID: 500, replyMarkup: nil)

    // then
    let body = try bodyObject(try #require(await harness.http.requests.first).body)
    #expect(body["reply_markup"] == nil)
  }
}
