import ClawTestSupport
import Foundation
import Synchronization
import Testing

@testable import ClawAgent
@testable import ClawCore

@Suite("AgentRuntime")
struct AgentRuntimeTests {
  @Test("a completed turn whose provider omitted usage debits an estimated count, never zero")
  func completedTurnWithoutProviderUsageDebitsEstimate() async throws {
    // given — a provider (e.g. a local server) that returns content but no usage object.
    let runtime = makeRuntime(
      provider: SequenceProvider([okResponse(content: "Hi!", usage: nil, costFromProvider: nil)])
    )

    // when
    let outcome = try await runtime.runTurn(
      makeTurnRequest(
        runID: 1,
        sessionID: 2,
        chatID: 3,
        context: BuildResult(
          messages: [ChatMessage(role: .user, content: "hello world")],
          ownerNotices: [],
          hasPrivateDataAccess: false
        )
      )
    )

    // then — usage is estimated: prompt from the sent context, completion from the reply. Never a
    // zero row, so the hard daily token breaker can still account for it.
    let (content, usage, _) = try requireCompleted(outcome.result)

    #expect(content == "Hi!")
    // estimated from the prompt/reply — non-zero so the breaker can account for the turn
    #expect(usage.promptTokens > 0)
    #expect(usage.completionTokens > 0)
    #expect(usage.isEstimated == true)
    #expect(usage.costSource == .heuristic)
    #expect(usage.costUSD > 0)  // never a silent $0 (D1/F19)
  }

  @Test("the budget preflight stops before any provider call or typing")
  func budgetPreflightStopsBeforeAnyCall() async throws {
    // given — today's tokens already near the ceiling, so any estimate trips it.
    let provider = SequenceProvider([okResponse()])
    let typing = RecordingTyping()
    let runtime = makeRuntime(provider: provider, typing: typing)

    // when
    let outcome = try await runtime.runTurn(
      makeTurnRequest(
        runID: 1,
        sessionID: 2,
        chatID: 3,
        context: BuildResult(
          messages: [ChatMessage(role: .user, content: "hi")],
          ownerNotices: [],
          hasPrivateDataAccess: false
        ),
        todayTokens: 999_999
      )
    )

    // then
    #expect(outcome.result == .budgetStopped(cap: BudgetGate.perDayTokenCap))
    #expect(await provider.requests.isEmpty)
    #expect(await typing.calls == 0)
  }

  @Test("a raced success under a won deadline books authoritative usage, not an estimate")
  func racedSuccessUnderTheDeadlineBooksAuthoritativeUsage() async throws {
    // given — the deadline fires first, but the provider finishes with a real, usage-bearing reply.
    // Its usage is authoritative, so the booked row must be the reconciled completed-call row — real
    // counts, provider cost — never the timeout estimate, while the owner still sees the degradation.
    let store = RecordingUsageStore()
    let response = okResponse(
      content: "landed under the deadline",
      usage: ChatUsage(promptTokens: 11, completionTokens: 13, totalTokens: 24),
      costFromProvider: 0.0021
    )
    let runtime = makeRuntime(
      provider: RacedSuccessProvider(response: response),
      usageStore: store,
      clock: ScriptedClock { _ in
        try? await Task.sleep(for: .milliseconds(1))
      }
    )

    // when
    let outcome = try await runtime.runTurn(
      makeTurnRequest(
        runID: 1,
        sessionID: 2,
        chatID: 3,
        context: BuildResult(
          messages: [ChatMessage(role: .user, content: "hello world")],
          ownerNotices: [],
          hasPrivateDataAccess: false
        )
      )
    )

    // then — the owner sees the timeout, but the row is authoritative: real counts and provider cost
    let (kind, usage) = try requireDegraded(outcome.result)
    #expect(kind == .providerUnavailable)
    let recorded = try #require(usage)
    #expect(recorded.isEstimated == false)
    #expect(recorded.costSource == .providerReturned)
    #expect(recorded.costUSD == 0.0021)
    #expect(recorded.promptTokens == 11)
    #expect(recorded.completionTokens == 13)
  }
}
