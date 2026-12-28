import ClawTestSupport
import Foundation
import Testing

@testable import ClawAgent
@testable import ClawCore

@Suite("Agent runtime route fallback")
struct AgentRuntimeFallbackTests {
  private func run(_ runtime: AgentRuntime) async throws -> TurnOutcome {
    try await runtime.runTurn(
      makeTurnRequest(runID: 1, sessionID: 1, chatID: 1, context: makeBuildResult())
    )
  }

  @Test("a failure the provider tagged as possibly-started never switches")
  func mayHaveStartedDoesNotSwitch() async throws {
    // given
    let started = ProviderFailure(
      cause: .quotaLimited(retryAfterSeconds: nil),
      accounting: .mayHaveStarted(observing: 7)
    )
    let primary = SequenceProvider([], then: started)
    let fallback = SequenceProvider([okResponse(content: "never reached")])
    let runtime = makeRuntime(primary: primary, fallback: fallback)

    // when
    let outcome = try await run(runtime)

    // then
    let (kind, _) = try requireDegraded(outcome.result)
    #expect(kind == .quotaLimited(retryAfterSeconds: nil))
    #expect(outcome.routeNotice == nil)
    #expect(await fallback.requests.isEmpty)
  }
}
