import Foundation
import Testing

@testable import ClawCore

@Suite
struct MemoryWriteRequestTests {
  @Test
  func stripsInvisibleAndBidiControlsFromStoredTextButShowsThemForConfirm() throws {
    // given
    let rawText = "alpha\u{200B}beta\u{202E}gamma"

    // when
    let request = try MemoryWriteBuilder.build(rawText: rawText, kind: .project, sessionID: nil)

    // then
    #expect(request.item.text == "alphabetagamma")
    #expect(request.confirmationText.contains("<U+200B>"))
    #expect(request.confirmationText.contains("<U+202E>"))
  }
}
