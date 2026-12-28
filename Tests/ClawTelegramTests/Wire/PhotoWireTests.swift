import ClawCore
import Foundation
import Testing

@testable import ClawTelegram

@Suite
struct PhotoWireTests {
  private let decoder = JSONDecoder()

  @Test
  func malformedRungsDegradeToPresenceOnlyWithoutFailingTheBatch() throws {
    // given — a rung missing file_id, which no future API shape may be allowed to turn into a
    // decode failure that stalls the whole getUpdates batch
    let json = """
      {
        "update_id": 13,
        "message": {
          "message_id": 202,
          "from": {"id": 42, "is_bot": false},
          "chat": {"id": 42},
          "photo": [{"width": 1280, "height": 960}]
        }
      }
      """

    // when
    let update = try decoder.decode(TUpdate.self, from: Data(json.utf8))
    let raw = try #require(update.toRawUpdate().message)

    // then — no usable rung means no attachment, but the unsupported-media path still works
    #expect(raw.photo == nil)
    #expect(raw.mediaKind == PhotoAttachment.mediaKindDescription)
  }
}
