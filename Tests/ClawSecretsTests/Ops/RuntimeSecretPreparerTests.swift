import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawSecrets

@Suite
struct RuntimeSecretPreparerTests {
  private typealias EnvKey = EnvSecretStore.EnvKey

  private static let fullEnvironment = [
    EnvKey.botToken: "123:telegram",
    EnvKey.llmAPIKey: "sk-unused-by-chatgpt",
    EnvKey.searchAPIKey: "search-key",
  ]

  @Test(arguments: [SecretStatePaths.keyName, SecretStatePaths.runtimeEnvelopeName])
  func withExactlyOneArtifactPresentPreparationFailsClosedAndMintsNothing(survivor: String) throws {
    // given — a partial encrypted setup. Login must not mint the missing half.
    let stateRoot = try makeTemporaryRoot(prefix: "claw-prepare")
    defer { try? FileManager.default.removeItem(at: stateRoot) }

    try EncryptedFileSecretStore.seal(
      Secrets(telegramBotToken: "999:sealed", llmAPIKey: nil),
      stateRoot: stateRoot
    )
    let paths = SecretStatePaths(stateRoot: stateRoot)
    let doomed = survivor == SecretStatePaths.keyName ? paths.runtimeEnvelope : paths.key
    try FileManager.default.removeItem(at: doomed)

    // when / then — the same fail-closed diagnostic the daemon gets at startup; never the env token.
    #expect(throws: SecretStoreError.self) {
      _ = try RuntimeSecretPreparer.prepare(stateRoot: stateRoot, environment: Self.fullEnvironment)
    }
    #expect(try entryNames(in: stateRoot) == [survivor])
  }

  @Test
  func rollbackNeverRemovesAKeyTheSealDidNotCreate() throws {
    // given — a key the owner already had (a re-seal, not a transition).
    let stateRoot = try makeTemporaryRoot(prefix: "claw-prepare")
    defer { try? FileManager.default.removeItem(at: stateRoot) }

    try EncryptedFileSecretStore.seal(
      Secrets(telegramBotToken: "999:sealed", llmAPIKey: nil),
      stateRoot: stateRoot
    )
    let paths = SecretStatePaths(stateRoot: stateRoot)
    let keyBefore = try Data(contentsOf: paths.key)
    let envelopeBefore = try Data(contentsOf: paths.runtimeEnvelope)

    // when
    #expect(throws: SecretStoreError.self) {
      _ = try EncryptedFileSecretStore.seal(
        Secrets(telegramBotToken: "111:new", llmAPIKey: nil),
        stateRoot: stateRoot,
        publisher: SecureFilePublisher(
          failpoint: SecureFilePublisher.Failpoint(.commit, on: SecretFile.envelope)
        )
      )
    }

    // then — a pre-existing artifact is not this operation's to delete, and the pre-commit failure
    // left the old envelope whole.
    #expect(try Data(contentsOf: paths.key) == keyBefore)
    #expect(try Data(contentsOf: paths.runtimeEnvelope) == envelopeBefore)
    #expect(
      try EncryptedFileSecretStore(stateRoot: stateRoot).loadSecrets().telegramBotToken
        == "999:sealed"
    )
  }
}
