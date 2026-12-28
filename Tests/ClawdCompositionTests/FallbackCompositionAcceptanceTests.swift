import ClawAgent
import ClawCore
import ClawData
import ClawLLM
import ClawTestSupport
import Foundation
import Testing

@testable import clawd

@Suite("Fallback composition acceptance")
struct FallbackCompositionAcceptanceTests {
  @Test("the fallback request carries its own endpoint and key")
  func fallbackRequestUsesItsOwnWire() async throws {
    // given — a daemon whose primary is the managed ChatGPT route and whose fallback is a
    // configured OpenAI-compatible endpoint with a key of its own
    var env = CompositionAcceptanceHarness.validEnv()
    env[AppConfig.EnvKey.llmModel] = CompositionAcceptance.qualifiedModel
    env[AcceptanceEnv.fallbackModel] = "gpt-4o"
    env[AcceptanceEnv.fallbackBaseURL] = FallbackWire.baseURL
    let harness = try await CompositionAcceptanceHarness.boot(
      environment: env,
      secrets: FallbackWire.secrets
    )

    // given — a transport that walls the plan off on the primary's endpoint and answers on the
    // fallback's, and the production roster composed over it
    let http = ScriptedHTTPExecutor([FallbackWire.quotaExhausted, .ok(FallbackWire.okCompletion)])
    let rosterStack = try harness.builder.makeRosterStack(http: http)
    let runtime = FallbackWire.makeRuntime(
      roster: rosterStack.roster,
      cooldown: harness.cooldown,
      stores: harness.stores
    )

    // when — one turn runs
    let outcome = try await runtime.runTurn(
      makeTurnRequest(
        runID: 1,
        sessionID: 1,
        chatID: 1,
        context: BuildResult(
          messages: [ChatMessage(role: .user, content: "what time is it?")],
          ownerNotices: [],
          hasPrivateDataAccess: false
        )
      )
    )

    // then — the turn was answered by the fallback, on the fallback's own wire
    guard case .completed(let content, _, _) = outcome.result else {
      Issue.record("expected the fallback to answer, got \(outcome.result)")
      return
    }
    #expect(content == "It is noon.")
    #expect(
      outcome.routeNotice == .switched(from: CompositionAcceptance.qualifiedModel, to: "gpt-4o")
    )

    let recorded = await http.recorded
    let last = try #require(recorded.last)
    #expect(last.url.hasPrefix(FallbackWire.baseURL))
    #expect(last.headers["Authorization"] == "Bearer \(FallbackWire.fallbackKey)")

    // then — every earlier request went to the primary's endpoint under the primary's credential,
    // so the two routes never shared a wire
    let earlier = recorded.dropLast()
    #expect(earlier.isEmpty == false)
    #expect(
      earlier.allSatisfy { request in
        request.url == FallbackWire.chatGPTURL
      }
    )
    #expect(
      earlier.allSatisfy { request in
        request.headers["Authorization"] == "Bearer acc-token"
      }
    )
  }
}

// MARK: - Wire Fixtures

/// The two-endpoint scripting the wire test drives: a ChatGPT primary that reports an exhausted
/// plan on every attempt, and an OpenAI-compatible fallback that answers.
private enum FallbackWire {
  static let baseURL = "https://fallback.example/v1"
  static let chatGPTURL = "https://chatgpt.com/backend-api/codex/responses"
  static let fallbackKey = "sk-fallback-key"

  static var secrets: Secrets {
    Secrets(
      telegramBotToken: "token",
      llmAPIKey: "sk-primary-key",
      searchAPIKey: nil,
      llmFallbackAPIKey: fallbackKey
    )
  }

  /// A clean throttle head: the plan is out, nothing was generated. `retry-after: 0` keeps the
  /// adapter's own retry pacing instant so the test spends no wall-clock proving the switch.
  static var quotaExhausted: ScriptedHTTPExecutor.Step {
    .stream(
      HTTPStreamHead(statusCode: 429, headers: ["retry-after": "0"]),
      [Data(#"{"error":{"code":"usage_limit_reached","message":"plan exhausted"}}"#.utf8)]
    )
  }

  static var okCompletion: HTTPResult {
    let json = """
      {"id":"cmpl-1","choices":[{"index":0,"message":{"role":"assistant","content":"It is noon."},\
      "finish_reason":"stop"}],\
      "usage":{"prompt_tokens":9,"completion_tokens":4,"total_tokens":13}}
      """
    return HTTPResult(statusCode: 200, headers: [:], body: Data(json.utf8))
  }

  /// The turn runtime over the composed roster. Typing and drafts are doubles because the wire
  /// under test is the LLM one; everything that decides which endpoint and which key is production.
  static func makeRuntime(
    roster: ProviderRoster,
    cooldown: any PrimaryRouteCooldownTracking,
    stores: ClawStores
  ) -> AgentRuntime {
    AgentRuntime(
      roster: roster,
      cooldown: cooldown,
      typingIndicator: NoopTyping(),
      draftStreamer: NoopRichDraftStreaming(),
      streamingEnabled: false,
      costResolver: CostResolver(
        priceTable: .empty,
        referenceUSDPerToken: RunBudget.default.referenceUSDPerToken
      ),
      budget: .default,
      usageStore: stores.usage,
      auditLog: stores.audit,
      clock: ContinuousClock()
    )
  }
}
