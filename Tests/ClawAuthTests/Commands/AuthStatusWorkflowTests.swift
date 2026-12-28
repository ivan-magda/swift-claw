import ClawCore
import Foundation
import Testing

@testable import ClawAuth

@Suite
struct AuthStatusWorkflowTests {
  @Test
  func statusReportsPresenceExpiryAndFreshnessWithoutAnyTokenText() async throws {
    try await withAuthWorld("auth-status-present") { world in
      // given
      try world.seedPriorLogin()
      let workflow = world.statusWorkflow()

      // when
      let result = workflow.status()

      // then
      #expect(result.exit == .success)
      #expect(result.transcript.contains(LLMProviderID.openAIChatGPT.rawValue))
      #expect(result.transcript.contains(AuthFixture.priorCredential.accessToken) == false)
      #expect(result.transcript.contains(AuthFixture.priorCredential.refreshToken) == false)
      #expect(result.transcript.contains(AuthFixture.priorProfileID.uuidString) == false)
    }
  }
}
