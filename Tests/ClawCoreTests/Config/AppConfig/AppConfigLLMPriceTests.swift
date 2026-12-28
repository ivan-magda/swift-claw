import Foundation
import Testing

@testable import ClawCore

@Suite
struct AppConfigLLMPriceTests {
  private typealias EnvKey = AppConfig.EnvKey

  private static let model = "openai/gpt-6-luna"

  /// A metered primary on an OpenAI-compatible endpoint, the route a configured price applies to.
  private func meteredEnv(_ overrides: [String: String] = [:]) -> [String: String] {
    [
      EnvKey.stateRoot: NSTemporaryDirectory(),
      EnvKey.llmBaseURL: "https://openrouter.example/api/v1",
      EnvKey.llmModel: Self.model,
    ].merging(overrides) { _, new in
      new
    }
  }

  @Test
  func onlyARouteThatCallsOpenRouterReadsItsCatalogPrice() throws {
    // given — the primary calls another endpoint and the fallback calls OpenRouter
    let env = meteredEnv([
      EnvKey.llmBaseURL: "https://litellm.example/v1",
      EnvKey.llmFallbackModel: "vendor/fallback-model",
      EnvKey.llmFallbackBaseURL: "https://openrouter.ai/api/v1",
    ])

    // when
    let config = try AppConfig.load(environment: env)

    // then — keyed by model reference, the key the cost resolver looks prices up by
    #expect(config.llm.openRouterReferences == ["vendor/fallback-model"])
  }
}
