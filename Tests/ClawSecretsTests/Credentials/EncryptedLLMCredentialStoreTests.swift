import ClawCore
import Crypto
import Foundation
import Testing

@testable import ClawSecrets

@Suite
struct EncryptedLLMCredentialStoreTests {
  /// A second provider that is never the subject of a save or a delete. Every mutation test carries
  /// it so "preserves unrelated records" is proven by a record the operation had no reason to touch.
  private let synthetic = LLMProviderID(rawValue: "synthetic-provider")

  @Test
  func deletingOneProvidersRecordPreservesAnUnrelatedProvidersRecord() throws {
    // given
    let stateRoot = try makeSealedRoot()
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let store = EncryptedLLMCredentialStore(stateRoot: stateRoot)
    let bystander = makeCredential(accessToken: "bystander-access")
    try store.save(bystander, providerID: synthetic)
    try store.save(makeCredential(), providerID: .openAIChatGPT)

    // when
    try store.delete(providerID: .openAIChatGPT)

    // then
    #expect(try store.load(providerID: .openAIChatGPT) == nil)
    #expect(try store.load(providerID: synthetic) == bystander)
  }

  @Test
  func theCredentialEnvelopeCarriesNoPlaintextTokenProfileOrAccountMetadata() throws {
    // given
    let stateRoot = try makeSealedRoot()
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let profileID = UUID()
    let credential = StoredOAuthCredential(
      profileID: profileID,
      accessToken: "ya29.owner@example.com.access-secret",
      refreshToken: "rt-owner@example.com.refresh-secret",
      expiresAt: Date(timeIntervalSince1970: 1_800_000_000)
    )

    // when
    try EncryptedLLMCredentialStore(stateRoot: stateRoot).save(
      credential,
      providerID: .openAIChatGPT
    )
    let envelope = try Data(contentsOf: envelopeURL(in: stateRoot))

    // then — a real byte search over the ciphertext at rest: no token, no account identifier, no
    // profile UUID in either case, no provider key and no field name of the payload's own schema.
    let forbidden = [
      credential.accessToken,
      credential.refreshToken,
      "owner@example.com",
      profileID.uuidString,
      profileID.uuidString.lowercased(),
      LLMProviderID.openAIChatGPT.rawValue,
      "providers",
      "profileID",
      "accessToken",
      "refreshToken",
      "expiresAt",
    ]
    for needle in forbidden {
      #expect(envelope.range(of: Data(needle.utf8)) == nil, "found \(needle) in the ciphertext")
    }
  }

  // MARK: - Concurrency

  @Test
  func concurrentLoadsObserveOnlyACompleteOldOrNewCredential() async throws {
    // given — a reader takes no lock: the rename is what makes a load atomic, so a reader must
    // never catch a half-written map. Every observation is one of the two complete records.
    let stateRoot = try makeSealedRoot()
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let store = EncryptedLLMCredentialStore(stateRoot: stateRoot)
    let older = makeCredential(accessToken: "older-access", refreshToken: "older-refresh")
    let newer = makeCredential(accessToken: "newer-access", refreshToken: "newer-refresh")
    try store.save(older, providerID: .openAIChatGPT)

    // when
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        for turn in 0..<20 {
          try store.save(turn.isMultiple(of: 2) ? newer : older, providerID: .openAIChatGPT)
        }
      }
      for _ in 0..<3 {
        group.addTask {
          for _ in 0..<40 {
            let observed = try store.load(providerID: .openAIChatGPT)
            #expect(observed == older || observed == newer)
          }
        }
      }
      try await group.waitForAll()
    }
  }

  @Test
  func theRuntimeEnvelopeAtTheCredentialPathFailsAuthenticationNotDecoding() throws {
    // given — both envelopes are sealed under the same key, so only the associated data can keep
    // them apart. Swapping them is what an owner does by accident and an attacker does on purpose.
    let stateRoot = try makeSealedRoot()
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let runtime = try Data(contentsOf: stateRoot.appendingPathComponent(SecretFile.envelope))
    try writeEnvelope(runtime, in: stateRoot)

    // when / then — asserted at the envelope seam, because the public one cannot tell the two
    // failures apart: the runtime plaintext is not a credential map, so a store that DID decrypt it
    // would refuse it a moment later at the decoder and report the very same closed error. Only
    // here does sharing the associated data change the observable outcome — it would hand back the
    // runtime secrets' plaintext instead of throwing.
    let key = try EncryptedFileSecretStore.openKey(at: SecretStatePaths(stateRoot: stateRoot).key)
    #expect(throws: LLMCredentialStoreError.malformedStorage) {
      _ = try EncryptedLLMCredentialStore.openEnvelope(runtime, key: key)
    }

    // … and the owner-facing seam still refuses it, whichever step did the refusing.
    #expect(throws: LLMCredentialStoreError.malformedStorage) {
      _ = try EncryptedLLMCredentialStore(stateRoot: stateRoot).load(providerID: .openAIChatGPT)
    }
  }

  @Test
  func aTamperedCiphertextIsRefused() throws {
    // given
    let stateRoot = try makeSealedRoot()
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    try EncryptedLLMCredentialStore(stateRoot: stateRoot).save(
      makeCredential(),
      providerID: .openAIChatGPT
    )

    // when
    var bytes = try Data(contentsOf: envelopeURL(in: stateRoot))
    bytes[bytes.count - 1] ^= 0xFF
    try writeEnvelope(bytes, in: stateRoot)

    // then
    #expect(throws: LLMCredentialStoreError.malformedStorage) {
      _ = try EncryptedLLMCredentialStore(stateRoot: stateRoot).load(providerID: .openAIChatGPT)
    }
  }
}

// MARK: - Disk Inspection

private extension EncryptedLLMCredentialStoreTests {
  func setPermissions(_ bits: Int, on url: URL) throws {
    try FileManager.default.setAttributes([.posixPermissions: bits], ofItemAtPath: url.path)
  }

  /// Plants exact bytes at the credential path with the mode the reader demands, so a test that
  /// means to exercise the content rules is not stopped by the metadata rules first.
  func writeEnvelope(_ bytes: Data, in stateRoot: URL) throws {
    let url = envelopeURL(in: stateRoot)
    try? FileManager.default.removeItem(at: url)
    try bytes.write(to: url)
    try setPermissions(0o600, on: url)
  }
}
