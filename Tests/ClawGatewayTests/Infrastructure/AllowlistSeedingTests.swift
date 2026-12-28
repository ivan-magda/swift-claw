import ClawCore
import Testing

@testable import ClawGateway

@Suite
struct AllowlistSeedingTests {
  @Test
  func strandsOwnersWhenSeedFailsWithOwnersConfigured() {
    // given a store whose seed throws and one configured owner
    let store = ThrowingAllowlist()

    // when
    let outcome = AllowlistSeeding.seed(into: store, owners: [42])

    // then — booting locked out must abort, so the failure is fatal and carries the store error
    #expect(outcome == .strandedOwners(.unexpected("boom")))
  }
}
