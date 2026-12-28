import ClawCore
import ClawSecrets
import ClawTestSupport
import Foundation
import Testing

@testable import ClawAuth

/// Drive the device, OAuth and catalog clients over scripted HTTP with a real credential store.
@Suite
struct ChatGPTAuthAcceptanceTests {
  @Test
  func loginWalksTheRealClientsToTheQualifiedAssignment() async throws {
    try await withAuthAcceptanceWorld("acc-auth-login") { world in
      // given
      let http = world.makeHTTP()
      let workflow = world.loginWorkflow(http: http)

      // when
      let result = await workflow.login()

      // then — the exact pinned URLs, in order, were reached by the real clients
      #expect(result.exit == .success)
      #expect(await http.requestedURLs == AcceptanceAuthFixture.orderedURLs)
      // the credential landed under a fresh profile
      let stored = world.storedCredential
      #expect(stored?.profileID == AcceptanceAuthFixture.freshProfileID)
      #expect(stored?.accessToken == AcceptanceAuthFixture.accessToken)
      #expect(stored?.refreshToken == AcceptanceAuthFixture.refreshToken)
      // the encrypted backend is now real on disk
      #expect(FileManager.default.fileExists(atPath: world.paths.key.path))
      #expect(FileManager.default.fileExists(atPath: world.paths.credentialEnvelope.path))
      // and the owner was handed the exact qualified model line
      #expect(world.terminal.transcript.contains("CLAW_LLM_MODEL=openai-chatgpt/gpt-5.4"))
    }
  }

  // MARK: - Preservation

  @Test
  func aFailedExchangePreservesThePriorCredential() async throws {
    try await withAuthAcceptanceWorld("acc-auth-exchange-fails") { world in
      // given — the token endpoint rejects the grant
      try world.seedPriorLogin()
      world.responses[ChatGPTProviderMetadata.tokenURL] = AcceptanceAuthFixture.result(
        400,
        #"{"error":"invalid_grant"}"#
      )
      let http = world.makeHTTP()
      let workflow = world.loginWorkflow(http: http)

      // when
      let result = await workflow.login()

      // then — the prior credential is exactly as it was, and the catalog was never reached
      #expect(result.exit == .commandFailure)
      #expect(world.storedCredential == AcceptanceAuthFixture.priorCredential)
      #expect(await http.requestedURLs.contains(ChatGPTProviderMetadata.modelsURL) == false)
    }
  }
}
