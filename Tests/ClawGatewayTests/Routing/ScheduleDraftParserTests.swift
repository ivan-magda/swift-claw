import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

@Suite
struct ScheduleDraftParserTests {
  private func jsonResponse(_ content: String) -> ChatResponse {
    ChatResponse(content: content, finishReason: "stop", usage: nil, costFromProvider: nil)
  }

  private static let draftJSON = """
    {"label":"morning digest","prompt":"Summarize my unread items",\
    "schedule":{"kind":"weekdays","time":"07:00","timezone":"Europe/Berlin"}}
    """

  private struct Fixture {
    let parser: ScheduleDraftParser
    let sessionID: Int64
  }

  private func makeFixture(
    provider: any LLMProvider,
    budget: RunBudget = .default,
    structuredOutput: StructuredOutputMode = .off,
    costPolicy: LLMCostPolicy = .metered,
    clock: any Clock<Duration> = ContinuousClock()
  ) throws -> Fixture {
    let queue = try TestDatabase.make()
    let sessions = SessionMessageStoreGRDB(writer: queue)
    let claim = try sessions.claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: "tg:dm:7",
        chatID: 7,
        userID: 7,
        text: "/schedule",
        isEdited: false,
        journalAdmission: nil,
        ts: Date()
      )
    )
    let parser = ScheduleDraftParser(
      roster: makeSingleRouteRoster(
        provider: provider,
        wireModel: "test-model",
        costPolicy: costPolicy
      ),
      usageStore: UsageStoreGRDB(writer: queue),
      budget: budget,
      costResolver: CostResolver(priceTable: .empty, referenceUSDPerToken: 0.000_015),
      structuredOutput: structuredOutput,
      clock: clock,
      logger: TestLog.silent
    )
    return Fixture(parser: parser, sessionID: claim.sessionID ?? 0)
  }

  @Test
  func includedPlanParseStillHonorsTheDayTokenCeiling() async throws {
    // given — a token ceiling the parse estimate alone exceeds; a subscription must not outrun it
    let budget = RunBudget(
      maxInputTokens: 100_000,
      maxOutputTokens: 4_096,
      wallClockDeadlineSeconds: 180,
      retryBudget: 3,
      perRunUSD: 0.50,
      perDayUSD: 10.00,
      proactivePerDayUSD: 2.00,
      referenceUSDPerToken: 0.000_015,
      dayTokenCeilingOverride: 10
    )
    let provider = SequenceProvider([jsonResponse(Self.draftJSON)])
    let fixture = try makeFixture(provider: provider, budget: budget, costPolicy: .includedPlan)

    // when
    let result = await fixture.parser.parse(ownerText: "x", sessionID: fixture.sessionID)

    // then — the token failsafe still binds under includedPlan, and the provider was never called
    #expect(result == .budgetDenied(cap: BudgetGate.perDayTokenCap))
    #expect(await provider.requests.isEmpty)
  }
}
