import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawTelegram

@Suite
struct MediaDownloadTests {
  private static let token = "123:SECRET-TOKEN"
  private static let getFileURL = "https://api.telegram.org/bot\(token)/getFile"
  private static let downloadURL = "https://api.telegram.org/file/bot\(token)/voice/file_3.oga"

  private func envelope(filePath: String?) -> HTTPResult {
    let pathField =
      filePath.map { path in
        ", \"file_path\": \"\(path)\""
      } ?? ""
    let body = """
      {"ok": true, "result": {"file_id": "F1", "file_unique_id": "U1"\(pathField)}}
      """
    return HTTPResult(statusCode: 200, headers: [:], body: Data(body.utf8))
  }

  @Test(arguments: ["/etc/passwd", "a/../../b", "x?y=1", "x#frag", "back\\slash"])
  func unsafeFilePathIsRefusedWithoutDownloading(path: String) async throws {
    // given — file_path is server-controlled; anything that could escape the URL prefix is refused
    let executor = RecordingHTTPExecutor(
      responses: [
        Self.getFileURL: envelope(filePath: path),
      ]
    )
    let client = TelegramClient(token: Self.token, http: executor)

    // when / then
    await #expect(throws: TelegramError.self) {
      _ = try await client.downloadFile(fileID: "F1", maxBytes: 1024)
    }
    #expect(
      await executor.requests.allSatisfy { request in
        request.method == .post
      }
    )
  }

  @Test
  func overCapBodyIsRefusedAsATypedFailureRatherThanTruncated() async throws {
    // given — a body one byte past the requested ceiling
    let executor = RecordingHTTPExecutor(
      responses: [
        Self.getFileURL: envelope(filePath: "voice/file_3.oga"),
        Self.downloadURL: HTTPResult(
          statusCode: 200,
          headers: [:],
          body: Data(repeating: 0xFF, count: 1_025)
        ),
      ]
    )
    let client = TelegramClient(token: Self.token, http: executor)

    // when / then — callers distinguish "too large" from "download broke", and get no short body
    await #expect(throws: HTTPTransportFailure.oversizedBody(cap: 1_024)) {
      _ = try await client.downloadFile(fileID: "F1", maxBytes: 1_024)
    }
  }
}
