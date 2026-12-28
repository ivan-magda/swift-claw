import ClawCore
import Crypto
import Foundation
import Testing

@testable import ClawSecrets

/// The credential map's crash-safety seam: what a failed publication leaves behind, and what an
/// uncertain one is allowed to report. Every failpoint here names `llm-credentials.enc` explicitly —
/// a bare failpoint would fire on the runtime seal's own publications and abort these tests before
/// they reached the code they claim to exercise.
@Suite
struct LLMCredentialStorePublicationTests {
  // MARK: - Uncertain commit

  @Test
  func aCommitThatCannotBeProvenDurableIsNotReportedAsASavedCredential() throws {
    // given — the rotation case that matters: an old credential on disk, a new one being written.
    let stateRoot = try makeSealedRoot()
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let older = makeCredential(accessToken: "older-access")
    try EncryptedLLMCredentialStore(stateRoot: stateRoot).save(older, providerID: .openAIChatGPT)
    let settled = try Data(contentsOf: envelopeURL(in: stateRoot))

    // when — the directory fsync fails on this entry, and keeps failing: the rename landed, so the
    // new bytes are visible, but nothing has proven a crash would not lose them.
    let newer = makeCredential(accessToken: "newer-access")
    let store = makeStore(stateRoot: stateRoot, failing: .directorySync)

    // then — visible is not durable. Returning here would hand a caller a credential that a crash
    // could revert, after the vendor already rotated the old one away.
    #expect(throws: LLMCredentialStoreError.commitUncertain) {
      try store.save(newer, providerID: .openAIChatGPT)
    }

    // The failpoint fired exactly where it was aimed: `.commitUncertain` is reachable only after
    // the rename, and the envelope on disk is no longer the one that was there before.
    #expect(try Data(contentsOf: envelopeURL(in: stateRoot)) != settled)
    #expect(
      try EncryptedLLMCredentialStore(stateRoot: stateRoot).load(providerID: .openAIChatGPT)
        == newer
    )
  }

  // MARK: - Uncertain-commit recovery

  @Test
  func recoveringACommitWhoseIntendedBytesAlreadyLandedSyncsRatherThanRepublishes() throws {
    // given — the ordinary uncertain commit: the rename took, only its durability is unproven.
    let stateRoot = try makeSealedRoot()
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let store = EncryptedLLMCredentialStore(stateRoot: stateRoot)
    let credential = makeCredential()
    try store.save(credential, providerID: .openAIChatGPT)
    let landed = try #require(SecureFilePublisher.facts(ofEntryAt: envelopeURL(in: stateRoot)))

    // when
    try store.recoverUncertainCommit(
      EncryptedLLMCredentialStore.CredentialMap(providers: [.openAIChatGPT: credential]),
      key: try openKey(in: stateRoot)
    )

    // then — the inode is the evidence of which branch ran: republishing would have renamed a new
    // one into place, so an unchanged identity proves the retry was the fsync alone.
    let after = try #require(SecureFilePublisher.facts(ofEntryAt: envelopeURL(in: stateRoot)))
    #expect(after.identity == landed.identity)
    #expect(try store.load(providerID: .openAIChatGPT) == credential)
  }
}

// MARK: - Fixtures

private extension LLMCredentialStorePublicationTests {
  /// A store whose publisher fails `step` on the credential envelope only. Naming the entry is what
  /// keeps the failpoint off the runtime seal that built the fixture.
  func makeStore(
    stateRoot: URL,
    failing step: SecureFilePublisher.Failpoint.Step
  ) -> EncryptedLLMCredentialStore {
    EncryptedLLMCredentialStore(
      stateRoot: stateRoot,
      publisher: SecureFilePublisher(
        failpoint: SecureFilePublisher.Failpoint(step, on: SecretStatePaths.credentialEnvelopeName)
      )
    )
  }

  func openKey(in stateRoot: URL) throws -> SymmetricKey {
    try EncryptedFileSecretStore.openKey(at: SecretStatePaths(stateRoot: stateRoot).key)
  }
}
