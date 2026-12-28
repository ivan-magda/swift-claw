import ClawCore
import ClawTestSupport
import Crypto
import Foundation
import Testing

#if canImport(Glibc)
  import Glibc
#else
  import Darwin
#endif

@testable import ClawSecrets

@Suite
struct KeyFileSecurityTests {
  private func writeKey(at url: URL, mode: Int) throws {
    try Data(repeating: 0xAB, count: EncryptedFileSecretStore.keyByteCount).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
  }

  @Test
  func rejectsWorldReadableKey() throws {
    // given
    let stateRoot = try makeTemporaryRoot(prefix: "claw-keysec")
    defer { try? FileManager.default.removeItem(at: stateRoot) }

    let keyURL = stateRoot.appendingPathComponent(SecretFile.key)
    try writeKey(at: keyURL, mode: 0o644)

    // when / then
    #expect(throws: SecretStoreError.self) {
      _ = try EncryptedFileSecretStore.openKey(at: keyURL)
    }
  }

  @Test
  func rejectsSymlinkedKey() throws {
    // given — a symlink whose target is a valid 0600 key; O_NOFOLLOW must still refuse it.
    let stateRoot = try makeTemporaryRoot(prefix: "claw-keysec")
    defer { try? FileManager.default.removeItem(at: stateRoot) }

    let realKey = stateRoot.appendingPathComponent("real.key")
    try writeKey(at: realKey, mode: 0o600)
    let linkURL = stateRoot.appendingPathComponent(SecretFile.key)
    try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: realKey)

    // when / then
    #expect(throws: SecretStoreError.self) {
      _ = try EncryptedFileSecretStore.openKey(at: linkURL)
    }
  }

  @Test
  func ensureKeyRefusesToMintOverAnUnreadableIncumbent() throws {
    // given — a key that exists but fails the metadata policy.
    let stateRoot = try makeTemporaryRoot(prefix: "claw-keysec")
    defer { try? FileManager.default.removeItem(at: stateRoot) }

    let keyURL = stateRoot.appendingPathComponent(SecretFile.key)
    try writeKey(at: keyURL, mode: 0o644)
    let before = try #require(SecureFilePublisher.facts(ofEntryAt: keyURL))

    // when / then — the answer to a key it cannot open is to stop, never to replace it: overwriting
    // would strand every envelope already sealed under it.
    var created = CreatedRuntimeArtifacts()
    #expect(throws: SecretStoreError.self) {
      _ = try EncryptedFileSecretStore.ensureKey(
        at: keyURL,
        publisher: SecureFilePublisher(),
        created: &created
      )
    }
    let after = try #require(SecureFilePublisher.facts(ofEntryAt: keyURL))
    #expect(after.identity == before.identity)
    #expect(created.key == nil)
  }
}
