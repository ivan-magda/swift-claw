import Foundation
import Testing

@testable import ClawCore

@Suite
struct ToolContractsTests {
  @Test
  func jsonValuePreservesIntegersBeyondDoublePrecision() throws {
    // given
    let raw = #"{"record_id":9007199254740993}"#

    // when
    let parsed = try #require(JSONValue.parse(raw))
    let encoded = try #require(CanonicalJSON.encode(parsed))

    // then
    #expect(parsed.objectValue?["record_id"] == .integer(9_007_199_254_740_993))
    #expect(encoded == raw)
  }
}
