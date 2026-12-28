import ClawCore
import Crypto
import Foundation
import Testing

@testable import ClawSecrets

@Suite
struct LLMFallbackAPIKeySecretTests {
  @Test
  func preFallbackEnvelopePayloadStillDecodes() throws {
    // given — the exact payload shape sealed before the fallback key existed: no
    // llm_fallback_api_key field at all. An owner's existing encrypted envelope must not break on
    // upgrade.
    let legacyPayload = Data(
      #"{"telegram_bot_token":"123:abc","llm_api_key":"sk-x","search_api_key":"exa-key-1"}"#.utf8
    )

    // when
    let decoded = try EncryptedFileSecretStore.decode(legacyPayload)

    // then
    #expect(decoded.telegramBotToken == "123:abc")
    #expect(decoded.llmAPIKey == "sk-x")
    #expect(decoded.searchAPIKey == "exa-key-1")
    #expect(decoded.llmFallbackAPIKey == nil)
  }
}
