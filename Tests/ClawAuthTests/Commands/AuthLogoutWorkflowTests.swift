import Foundation
import Testing

@testable import ClawAuth

@Suite
struct AuthLogoutWorkflowTests {
  @Test
  func aHeldLockStopsLogoutBeforeItReadsOrDeletesAnything() async throws {
    try await withAuthWorld("auth-logout-locked") { world in
      // given
      try world.seedPriorLogin()
      world.lockFailure = .held
      let workflow = world.logoutWorkflow()

      // when
      let result = workflow.logout()

      // then
      #expect(result.exit == .commandFailure)
      #expect(result.transcript.lowercased().contains("stop"))
      #expect(world.log.recorded.isEmpty)
      // The credential the daemon is using is exactly as it was.
      #expect(try world.loadStoredCredential() == AuthFixture.priorCredential)
    }
  }
}
