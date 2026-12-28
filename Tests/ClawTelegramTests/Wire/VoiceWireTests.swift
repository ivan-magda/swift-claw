import ClawCore
import Foundation
import Testing

@testable import ClawTelegram

@Suite
struct VoiceWireTests {
  private let decoder = JSONDecoder()

  @Test
  func voiceWithoutAFileIDDegradesToPresenceOnly() throws {
    // given — a malformed (or future-shaped) voice payload with no download handle
    let json = """
      {
        "update_id": 9,
        "message": {
          "message_id": 102,
          "from": {"id": 42, "is_bot": false},
          "chat": {"id": 42},
          "voice": {}
        }
      }
      """

    // when
    let update = try decoder.decode(TUpdate.self, from: Data(json.utf8))
    let raw = try #require(update.toRawUpdate().message)

    // then — the batch still decodes; the message keeps only the unsupported-media marker
    #expect(raw.voice == nil)
    #expect(raw.mediaKind == VoiceAttachment.mediaKindDescription)
  }
}
