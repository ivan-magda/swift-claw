import ClawCore
import ClawTestSupport
import Testing

@testable import ClawAgent

@Suite
struct AgentRuntimeCarryOverTests {
  @Test
  func carriedOverSpendStopsBeforeAnyProviderCall() async throws {
    // given — a run that already spent its entire per-run USD budget before it suspended; the
    // resume must inherit that spend so a suspend cycle can't reset the cap (§6.3 no cap evasion)
    let provider = SequenceProvider([okResponse(content: "should never send")])
    let runtime = makeRuntime(provider: provider)
    let carryOver = ResumeUsage(
      rounds: 1,
      toolCalls: 0,
      tokens: 0,
      costUSD: RunBudget.default.perRunUSD + 1
    )

    // when
    let outcome = try await runtime.runTurn(
      makeTurnRequest(
        runID: 1,
        sessionID: 1,
        chatID: 7,
        context: makeBuildResult(),
        carryOver: carryOver
      )
    )

    // then — the per-run spend cap trips on the carried total; the provider is never reached
    #expect(outcome.result == .budgetStopped(cap: BudgetGate.perRunSpendCap))
    #expect(await provider.requests.isEmpty)
  }
}
