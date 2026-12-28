import ClawCore
import ClawTestSupport
import Foundation
import Logging
import Testing
@testable import ClawGateway

/// One blind, tool-free evaluation per eligible run: nothing reaches the network before the
/// authorize-and-start transaction says so, nothing is retried into a second call, and every
/// verdict lands in the same commit as the operation that paid for it.
@Suite
struct OperationRunnerTests {
  @Test
  func aCarrierNeedingRedactionIsDeniedWithoutACall() async throws {
    // given — the run's own answer quotes a secret, so the exact bytes would change under redaction
    let env = try EvaluationRunEnvironment.make(
      reply: EvaluationRunEnvironment.noIssueReply,
      finalOutput: "The token is sk-live-41 and the price rose.",
      secretValues: ["sk-live-41"]
    )

    // when
    await env.runner.runEvaluation(runID: env.runID, now: env.now)

    // then — denied whole, never sent redacted, and never retried
    #expect(await env.provider.requests.isEmpty)
    #expect(try env.operationState() == .failedNoCall)
    #expect(try env.failureCode() == .carrierPolicyDenied)
  }
}
