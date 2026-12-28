import ClawCore
import Testing

@Suite
struct LLMRouteTests {
  @Test(arguments: [
    "openai-chatgpt/gpt 5",
    "openai-chatgpt/gpt\n5",
    "openai-chatgpt/$(id)",
    "openai-chatgpt/-gpt-5.4",
    "openai-chatgpt//model",
    "openai-chatgpt/gpt\u{200B}5",
  ])
  func unsafeQualifiedSuffixBytesAreRejected(reference: String) {
    // given an invalid managed model, even a configured fallback endpoint must stay unused
    func unexpectedURL() -> String {
      Issue.record("Tried to route a managed model to the configured URL")
      return "https://api.example.com/v1"
    }

    // when / then
    #expect(throws: ConfigError.unsafeQualifiedModelSuffix(reference: reference)) {
      try LLMProviderRegistry.resolve(modelReference: reference, configuredBaseURL: unexpectedURL())
    }
  }

  @Test(arguments: [
    ("https://openrouter.ai/api/v1", true),
    ("https://OpenRouter.ai/api/v1", true),
    ("https://api.openai.com/v1", false),
    ("http://localhost:11434/v1", false),
    ("", false),
    ("not a url", false),
  ])
  func openRouterDetectionMatchesTheHost(endpoint: String, expected: Bool) {
    // given / when / then — detection is an exact, case-insensitive host match
    #expect(LLMEgressIdentity.isOpenRouter(endpoint: endpoint) == expected)
  }
}
