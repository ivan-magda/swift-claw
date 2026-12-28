import ClawCore
import Foundation
import Testing

@testable import ClawData

@Suite
struct FeedbackStoreTests {
  @Test
  func consumedNonceCannotReplayAndRevisionAdvancesExactlyOnce() throws {
    // given
    let env = try FeedbackStoreEnvironment.make()
    let target = env.target(nonce: "single-use", signal: .resultUseful, subject: "41")
    try env.seedTargets([target], chunks: [])
    let tap = env.tap(target: target, signal: .resultUseful, updateID: 7)

    // when — a fresh transport update reaches the already-consumed nonce a second time
    let first = try env.consume(tap)
    let second = try env.consume(env.tap(target: target, signal: .resultUseful, updateID: 8))

    // then — dropping `consumed_at IS NULL` would append twice and double-increment the revision
    guard case .recorded(let event) = first else {
      Issue.record("expected the first tap to record")
      return
    }
    #expect(event.transportUpdateID == tap.transportUpdateID)
    #expect(second == .alreadyConsumed)
    #expect(try env.eventCount() == 1)
    #expect(try env.feedbackRevision() == 1)
  }
}
