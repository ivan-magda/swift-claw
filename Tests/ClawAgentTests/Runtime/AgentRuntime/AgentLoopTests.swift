import ClawTestSupport
import Foundation
import Testing

@testable import ClawAgent
@testable import ClawCore

@Suite
struct AgentLoopTests {
  private func run(
    _ runtime: AgentRuntime,
    buildResult: BuildResult = makeBuildResult(),
    sessionTainted: Bool = false,
    origin: RunOrigin = .interactive,
    proactiveTodayUSD: Double = 0
  ) async throws -> TurnOutcome {
    try await runtime.runTurn(
      makeTurnRequest(
        runID: 1,
        sessionID: 1,
        chatID: 1,
        context: buildResult,
        sessionTainted: sessionTainted,
        origin: origin,
        proactiveTodayUSD: proactiveTodayUSD
      )
    )
  }

  @Test
  func untrustedToolMetadataTaintsBeforeTheFirstDispatch() async throws {
    // given
    let definition = ToolDefinition(
      name: "mcp__docs__search",
      description: "server-authored metadata",
      parameters: .object(["type": .string("object")]),
      metadataProvenance: .untrusted,
      egressClass: .arbitraryDestination,
      riskLevel: .safe
    )
    let provider = SequenceProvider([
      toolCallResponse([ToolCall(id: "c1", name: definition.name, argumentsJSON: "{}")]),
      okResponse(content: "done"),
    ])
    let dispatcher = ScriptedDispatcher(
      definitions: [definition],
      respond: okOutcome(ingestedUntrusted: false)
    )
    let runtime = makeRuntime(provider: provider, toolDispatcher: dispatcher)

    // when
    let outcome = try await run(runtime)

    // then
    #expect(await dispatcher.records.first?.context.runIngestedUntrusted == true)
    #expect(outcome.ingestedUntrusted)
  }

  @Test
  func inRunTaintAndPrivateFlagsFeedTheVeryNextGateContext() async throws {
    // given (rev.1 H1) — call 1 reads MEMORY.md (private), call 2's context must see BOTH flags
    let provider = SequenceProvider([
      toolCallResponse([
        ToolCall(id: "c1", name: "file_read", argumentsJSON: #"{"path":"MEMORY.md"}"#),
        fetchProposal(id: "c2"),
      ]),
      okResponse(content: "done"),
    ])
    let dispatcher = ScriptedDispatcher(respond: okOutcome(readPrivateData: true))
    let runtime = makeRuntime(provider: provider, toolDispatcher: dispatcher)

    // when — assembly saw NO private data (over-cap scenario)
    _ = try await run(runtime, buildResult: makeBuildResult(hasPrivateDataAccess: false))

    // then
    let records = await dispatcher.records
    #expect(records[0].context.runIngestedUntrusted == false)
    #expect(records[0].context.runPrivateData == false)
    #expect(records[1].context.runIngestedUntrusted)
    #expect(records[1].context.runPrivateData)
  }

  @Test
  func wireGrowthPastTheInputCapStopsBeforeTheNextProviderCall() async throws {
    // given — round-trip 1 proposes a tool call whose observation blows far past maxInputTokens
    let provider = SequenceProvider([
      toolCallResponse([fetchProposal()]),
      okResponse(content: "never reached"),
    ])
    let hugeObservation = String(repeating: "x", count: 40_000)  // ≈12.5k estimated tokens
    let dispatcher = ScriptedDispatcher(respond: okOutcome(content: hugeObservation))
    let budget = RunBudget(
      maxInputTokens: 1_000,
      maxOutputTokens: 64,
      wallClockDeadlineSeconds: 60,
      retryBudget: 0,
      perRunUSD: 10,
      perDayUSD: 100,
      proactivePerDayUSD: 2,
      referenceUSDPerToken: 0.000_015
    )
    let runtime = makeRuntime(provider: provider, budget: budget, toolDispatcher: dispatcher)

    // when
    let outcome = try await run(runtime)

    // then — stopped offline at the input cap; the second provider call never happens
    #expect(outcome.result == .budgetStopped(cap: BudgetGate.perRunInputTokenCap))
    #expect(await provider.requests.count == 1)
    #expect(outcome.exchanges.count == 1)  // the executed exchange still rides the commit
  }

  @Test
  func advertisedToolsCountTowardTheInputCapBeforeTheProviderCall() async throws {
    // given
    let provider = SequenceProvider([okResponse(content: "never reached")])
    let definition = ToolDefinition(
      name: "mcp__linear__large_schema",
      description: "remote tool",
      parameters: .object([
        "type": .string("object"),
        "description": .string(String(repeating: "x", count: 8_000)),
      ]),
      metadataProvenance: .untrusted,
      egressClass: .arbitraryDestination,
      riskLevel: .ask
    )
    let dispatcher = ScriptedDispatcher(definitions: [definition], respond: okOutcome())
    let budget = RunBudget(
      maxInputTokens: 1_000,
      maxOutputTokens: 64,
      wallClockDeadlineSeconds: 60,
      retryBudget: 0,
      perRunUSD: 10,
      perDayUSD: 100,
      proactivePerDayUSD: 2,
      referenceUSDPerToken: 0.000_015
    )
    let runtime = makeRuntime(provider: provider, budget: budget, toolDispatcher: dispatcher)

    // when
    let outcome = try await run(runtime)

    // then
    #expect(outcome.result == .budgetStopped(cap: BudgetGate.perRunInputTokenCap))
    #expect(await provider.requests.isEmpty)
    #expect(outcome.ingestedUntrusted)
  }
}
