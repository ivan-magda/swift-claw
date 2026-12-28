import ClawCore
import ClawTestSupport
import Crypto
import Foundation
import Testing

@testable import ClawSecrets

@Suite
struct EncryptedFileSecretStoreTests {
  @Test
  func anEnvelopeWrittenBeforeThePublicationProtocolStillDecrypts() throws {
    // given — a byte-for-byte reconstruction of what an installation sealed by the previous
    // implementation has on disk: a version-1 envelope authenticated under AAD [1], written by
    // Foundation's atomic write (which creates 0644), beside a 0600 key. Nothing about the new
    // read path may lock that owner out of their own secrets.
    //
    // The version byte and the AAD are frozen literals, never `envelopeVersion`: what is on those
    // owners' disks is the number 1, and a fixture that tracked the constant would follow a future
    // bump straight past the breakage it exists to catch.
    let stateRoot = try makeTemporaryRoot(prefix: "claw-secrets")
    defer { try? FileManager.default.removeItem(at: stateRoot) }

    let keyData = Data(repeating: 0x5A, count: EncryptedFileSecretStore.keyByteCount)
    let keyURL = stateRoot.appendingPathComponent(SecretFile.key)
    try keyData.write(to: keyURL)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)

    let payload = try JSONEncoder().encode([
      "telegram_bot_token": "123:legacy",
      "llm_api_key": "sk-legacy",
      "search_api_key": "search-legacy",
    ])
    let sealed = try AES.GCM.seal(
      payload,
      using: SymmetricKey(data: keyData),
      authenticating: Data([1])
    )
    let envelopeURL = stateRoot.appendingPathComponent(SecretFile.envelope)
    let combined = try #require(sealed.combined)
    try (Data([1]) + combined).write(to: envelopeURL, options: .atomic)

    // when
    let loaded = try EncryptedFileSecretStore(stateRoot: stateRoot).loadSecrets()

    // then
    #expect(
      loaded
        == Secrets(
          telegramBotToken: "123:legacy",
          llmAPIKey: "sk-legacy",
          searchAPIKey: "search-legacy"
        )
    )
  }

  @Test
  func tamperedCiphertextFailsClosed() throws {
    // given
    let stateRoot = try makeTemporaryRoot(prefix: "claw-secrets")
    defer { try? FileManager.default.removeItem(at: stateRoot) }

    try EncryptedFileSecretStore.seal(
      Secrets(telegramBotToken: "123:abc", llmAPIKey: nil),
      stateRoot: stateRoot
    )
    let envelopeURL = stateRoot.appendingPathComponent(SecretFile.envelope)
    var bytes = try Data(contentsOf: envelopeURL)

    // when — flip a byte deep in the ciphertext (past the version + nonce).
    bytes[bytes.count - 1] ^= 0xFF
    try bytes.write(to: envelopeURL)

    // then
    #expect(throws: SecretStoreError.self) {
      try EncryptedFileSecretStore(stateRoot: stateRoot).loadSecrets()
    }
  }
}
