import ClawTestSupport
import Foundation
import Logging
import Testing

@testable import ClawAgent
@testable import ClawCore

@Suite
struct LoopPersistenceContractTests {
  private func run(_ runtime: AgentRuntime) async throws -> TurnOutcome {
    try await runtime.runTurn(
      makeTurnRequest(runID: 1, sessionID: 1, chatID: 1, context: makeBuildResult())
    )
  }

  @Test
  func intermediateRoundTripsWriteUsageImmediatelyFinalRidesTheCommit() async throws {
    // given — two tool round-trips then a final answer (D6)
    let provider = SequenceProvider([
      toolCallResponse([fetchProposal(id: "c1")]),
      toolCallResponse([fetchProposal(id: "c2")]),
      okResponse(content: "done"),
    ])
    let usageStore = RecordingUsageStore()
    let runtime = makeRuntime(
      provider: provider,
      toolDispatcher: ScriptedDispatcher(respond: okOutcome()),
      usageStore: usageStore
    )

    // when
    let outcome = try await run(runtime)

    // then — exactly the two INTERMEDIATE rows were written; the final row rides TurnResult
    #expect(usageStore.recorded.count == 2)
    let completed = try requireCompleted(outcome.result)
    #expect(completed.usage.promptTokens > 0)
  }

  @Test
  func usageWriteFailureHaltsProviderCallsAndDegradesAccountingFailed() async throws {
    // given — the first intermediate write fails (non-diskFull)
    let provider = SequenceProvider([
      toolCallResponse([fetchProposal(id: "c1")]),
      okResponse(content: "never reached"),
    ])
    let usageStore = RecordingUsageStore(failOnWrite: 1)
    let runtime = makeRuntime(
      provider: provider,
      toolDispatcher: ScriptedDispatcher(respond: okOutcome()),
      usageStore: usageStore
    )

    // when
    let outcome = try await run(runtime)

    // then — no further provider calls; the pinned degradation; usage nil (§6 — review H2)
    let degraded = try requireDegraded(outcome.result)
    #expect(degraded.kind == .accountingFailed)
    #expect(degraded.usage == nil)
    #expect(await provider.requests.count == 1)
  }

  @Test
  func auditWriteDiskFullPropagates() async throws {
    // given
    let provider = SequenceProvider([toolCallResponse([fetchProposal(id: "c1")]), okResponse()])
    let auditLog = RecordingAuditLog(thrown: StoreError.diskFull)
    let runtime = makeRuntime(
      provider: provider,
      toolDispatcher: ScriptedDispatcher(respond: okOutcome()),
      auditLog: auditLog
    )

    // when / then
    await #expect(throws: StoreError.diskFull) {
      _ = try await self.run(runtime)
    }
  }
}
