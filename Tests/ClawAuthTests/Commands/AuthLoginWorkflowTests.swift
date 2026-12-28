import ClawCore
import ClawSecrets
import Foundation
import Testing

@testable import ClawAuth

@Suite
struct AuthLoginWorkflowTests {
  /// Exactly one encrypted artifact is the state login must never repair by minting the other. It
  /// fails closed with the daemon's own repair guidance, and creates nothing.
  @Test
  func aPartialEncryptedStateFailsClosedWithRepairGuidance() async throws {
    try await withAuthWorld("auth-login-partial") { world in
      // given — seal, then remove the envelope: the key alone remains
      _ = try RuntimeSecretPreparer.prepare(stateRoot: world.root, environment: world.environment)
      try FileManager.default.removeItem(at: world.paths.runtimeEnvelope)
      #expect(FileManager.default.fileExists(atPath: world.paths.key.path))
      let workflow = world.loginWorkflow()

      // when
      let result = await workflow.login()

      // then
      #expect(result.exit == .secretLoadFailure)
      #expect(world.terminal.transcript.contains("clawd secrets seal"))
      #expect(world.log.recorded == [.lockAcquired, .lockReleased])
      // The half that was already there is untouched, and no credential joined it.
      #expect(FileManager.default.fileExists(atPath: world.paths.key.path))
      #expect(FileManager.default.fileExists(atPath: world.paths.runtimeEnvelope.path) == false)
      #expect(FileManager.default.fileExists(atPath: world.paths.credentialEnvelope.path) == false)
    }
  }

  /// A pair with no refresh token cannot be stored into a refresh loop, so it is refused rather than
  /// saved — and refusing it must cost the owner nothing they already had.
  @Test
  func anExchangeWithoutARefreshTokenPreservesThePriorCredential() async throws {
    try await withAuthWorld("auth-login-no-refresh") { world in
      // given
      try world.seedPriorLogin()
      world.exchangeOutcome = .pair(
        ChatGPTTokenPair(
          accessToken: AuthFixture.accessToken,
          refreshToken: nil,
          expiresAt: AuthFixture.expiry
        )
      )
      let workflow = world.loginWorkflow()

      // when
      let result = await workflow.login()

      // then
      #expect(result.exit == .commandFailure)
      #expect(try world.loadStoredCredential() == AuthFixture.priorCredential)
    }
  }
}
