import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawSecrets

@Suite
struct SecretStoreResolverTests {
  private typealias EnvKey = EnvSecretStore.EnvKey

  @Test
  func envelopeWithoutKeyFailsClosedNeverFallsBackToEnv() throws {
    // given — a partial encrypted setup: secrets.enc present, secret.key missing, env token set.
    let stateRoot = try makeTemporaryRoot(prefix: "claw-resolve")
    defer { try? FileManager.default.removeItem(at: stateRoot) }

    try EncryptedFileSecretStore.seal(
      Secrets(telegramBotToken: "123:abc", llmAPIKey: nil),
      stateRoot: stateRoot
    )
    try FileManager.default.removeItem(at: stateRoot.appendingPathComponent(SecretFile.key))

    // when — selection must require encrypted (it exists partially), not fall back to env.
    let resolution = SecretStoreResolver.resolve(
      stateRoot: stateRoot,
      environment: [EnvKey.botToken: "999:env-token"]
    ) { _ in }

    // then
    #expect(resolution.backend == .encrypted)
    #expect(throws: SecretStoreError.self) {
      try resolution.store.loadSecrets()  // never returns the env token
    }
  }
}
