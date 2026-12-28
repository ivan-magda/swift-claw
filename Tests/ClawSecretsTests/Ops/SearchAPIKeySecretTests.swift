import ClawCore
import Crypto
import Foundation
import Testing

@testable import ClawSecrets

@Suite
struct SearchAPIKeySecretTests {
  @Test
  func preThreeBEnvelopePayloadStillDecodes() throws {
    // given — the exact payload shape sealed before 3b (no search_api_key)
    let legacyPayload = Data(#"{"telegram_bot_token":"123:abc","llm_api_key":"sk-x"}"#.utf8)

    // when
    let decoded = try EncryptedFileSecretStore.decode(legacyPayload)

    // then
    #expect(decoded.telegramBotToken == "123:abc")
    #expect(decoded.llmAPIKey == "sk-x")
    #expect(decoded.searchAPIKey == nil)
  }
}
