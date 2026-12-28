import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawTools

@Suite
struct FakeIPDetectorTests {
  private let poolAddressOne: ResolvedAddress
  private let poolAddressTwo: ResolvedAddress
  private let poolAddressThree: ResolvedAddress
  private let publicAddress: ResolvedAddress

  init() throws {
    poolAddressOne = try #require(ResolvedAddress.parse("198.18.0.84"))
    poolAddressTwo = try #require(ResolvedAddress.parse("198.18.0.85"))
    poolAddressThree = try #require(ResolvedAddress.parse("198.19.255.1"))
    publicAddress = try #require(ResolvedAddress.parse("93.184.216.34"))
  }

  /// Fixed canary hosts and a fixed "nonexistent" host so the scripted table can address them.
  private func makeDetector(table: [String: [ResolvedAddress]]) -> FakeIPDetector {
    FakeIPDetector(
      resolver: ScriptedResolver(table: table),
      publicCanaryHosts: ["canary-one.example", "canary-two.example"]
    ) {
      "never-registered.example"
    }
  }

  @Test
  func mixedAnswerForOneCanaryMeansInactive() async {
    // given — one canary answers with both a pool and a real address
    let detector = makeDetector(table: [
      "canary-one.example": [poolAddressOne, publicAddress],
      "canary-two.example": [poolAddressTwo],
      "never-registered.example": [poolAddressThree],
    ])

    // when / then
    #expect(await detector.detect() == .inactive)
  }
}
