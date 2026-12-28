import Foundation
import Testing

@testable import ClawCore
@testable import ClawLLM

@Suite
struct SSEParserTests {
  @Test
  func eofMidEventThrowsTruncated() throws {
    // given
    var parser = SSEParser()
    _ = try parser.push(Data("data: {\"choices\":[".utf8))

    // then
    #expect(throws: SSEParserError.truncatedEvent) {
      _ = try parser.finish()
    }
  }

  @Test
  func boundsAccumulatedContentAcrossManySmallValidDeltas() throws {
    // given
    var parser = SSEParser(
      maxEventBytes: 128,
      maxBufferedBytes: LLMStreamLimits.maxAccumulatedContentBytes,
      maxAccumulatedContentBytes: 5
    )
    let event = Data("data: {\"choices\":[{\"delta\":{\"content\":\"ab\"}}]}\n\n".utf8)

    // when
    _ = try parser.push(event)
    _ = try parser.push(event)

    // then
    #expect(throws: SSEParserError.accumulatedContentTooLarge) {
      _ = try parser.push(event)
    }
  }
}
