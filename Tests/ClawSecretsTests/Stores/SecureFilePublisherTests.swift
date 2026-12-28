import ClawTestSupport
import Foundation
import Testing

@testable import ClawSecrets

@Suite
struct SecureFilePublisherTests {
  private let anyMode = SecureFilePublisher.ReadPolicy(
    maximumByteCount: 1024,
    requiredPermissionBits: nil
  )

  // MARK: - Exclusive publication

  @Test
  func anExclusivePublishOntoAnExistingPathRefusesToClobberIt() throws {
    // given — the loser of a create race: an incumbent already holds the name.
    let stateRoot = try makeTemporaryRoot(prefix: "claw-exclusive")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let target = SecretStatePaths(stateRoot: stateRoot).key
    let incumbent = try SecureFilePublisher().publish(Data("incumbent".utf8), to: target)

    // when
    #expect(throws: SecureFileError.alreadyExists(SecretStatePaths.keyName)) {
      _ = try SecureFilePublisher().publish(Data("challenger".utf8), to: target, mode: .exclusive)
    }

    // then — the incumbent's inode, not merely its bytes: a clobber that happened to write the same
    // content would still have destroyed the file the envelope beside it is sealed under.
    let onDisk = try #require(SecureFilePublisher.facts(ofEntryAt: target))
    #expect(onDisk.identity == incumbent.identity)
    #expect(try Data(contentsOf: target) == Data("incumbent".utf8))
    #expect(try entryNames(in: stateRoot) == [SecretStatePaths.keyName])
  }

  @Test
  func anExclusivePublishRefusesASymlinkStandingAtTheTargetWithoutFollowingIt() throws {
    // given — a symlink planted at the key path, aimed at a file elsewhere.
    let stateRoot = try makeTemporaryRoot(prefix: "claw-exclusive")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let target = SecretStatePaths(stateRoot: stateRoot).key
    let elsewhere = stateRoot.appendingPathComponent("elsewhere.bin")
    try Data("victim".utf8).write(to: elsewhere)
    try FileManager.default.createSymbolicLink(at: target, withDestinationURL: elsewhere)

    // when / then — the link is a name that is taken, not a redirect: the write must land nowhere.
    #expect(throws: SecureFileError.alreadyExists(SecretStatePaths.keyName)) {
      _ = try SecureFilePublisher().publish(Data("attacker".utf8), to: target, mode: .exclusive)
    }
    #expect(try Data(contentsOf: elsewhere) == Data("victim".utf8))
  }

  // MARK: - Failpoints

  @Test(arguments: [
    SecureFilePublisher.Failpoint.Step.tempWrite,
    SecureFilePublisher.Failpoint.Step.fileSync,
    SecureFilePublisher.Failpoint.Step.commit,
  ])
  func everyPreCommitFailpointLeavesTheOldValueAndNoTemporaryEntry(
    step: SecureFilePublisher.Failpoint.Step
  ) throws {
    // given
    let stateRoot = try makeTemporaryRoot(prefix: "claw-publish")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let target = SecretStatePaths(stateRoot: stateRoot).credentialEnvelope
    _ = try SecureFilePublisher().publish(Data("old".utf8), to: target)

    // when
    let failing = SecureFilePublisher(failpoint: SecureFilePublisher.Failpoint(step))

    // then — nothing claimed the name, so the old value is still the whole truth on disk.
    #expect(throws: SecureFileError.self) {
      _ = try failing.publish(Data("new".utf8), to: target)
    }
    #expect(try Data(contentsOf: target) == Data("old".utf8))
    #expect(try entryNames(in: stateRoot) == [SecretStatePaths.credentialEnvelopeName])
  }

  @Test
  func aDirectorySyncFailpointReportsCommitUncertainWithTheNewValueInPlace() throws {
    // given
    let stateRoot = try makeTemporaryRoot(prefix: "claw-publish")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let target = SecretStatePaths(stateRoot: stateRoot).credentialEnvelope
    _ = try SecureFilePublisher().publish(Data("old".utf8), to: target)

    // when — the rename committed; only its durability is unproven.
    let outcome = try SecureFilePublisher(failpoint: SecureFilePublisher.Failpoint(.directorySync))
      .publish(Data("new".utf8), to: target)

    // then — a caller must not treat this as "nothing was written".
    #expect(outcome.isCommitUncertain)
    #expect(try Data(contentsOf: target) == Data("new".utf8))
  }

  @Test
  func durabilityRecoveryRefusesASubstitutedIdentity() throws {
    // given
    let stateRoot = try makeTemporaryRoot(prefix: "claw-publish")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let target = SecretStatePaths(stateRoot: stateRoot).credentialEnvelope
    let outcome = try SecureFilePublisher(failpoint: SecureFilePublisher.Failpoint(.directorySync))
      .publish(Data("original".utf8), to: target)
    try FileManager.default.removeItem(at: target)
    _ = try SecureFilePublisher().publish(Data("substitute".utf8), to: target)

    // when
    let durable = SecureFilePublisher().proveDurable(outcome, at: target)

    // then
    #expect(durable == false)
    #expect(try Data(contentsOf: target) == Data("substitute".utf8))
  }

  @Test
  func aPolicyWithoutAModeRequirementStillRejectsAForeignOwner() {
    // given
    let facts = SecureFileFacts(
      device: 1,
      inode: 2,
      isRegularFile: true,
      permissionBits: 0o644,
      // Modular increment stays different even when the host UID is UInt32.max.
      ownerUID: getuid() &+ 1,
      byteCount: 8,
      modificationNanoseconds: 0
    )

    // when / then — relaxing the mode rule must not relax ownership.
    #expect(throws: SecureFileError.self) {
      try SecureFilePublisher.validate(
        facts,
        name: "probe.bin",
        policy: anyMode,
        expectedUID: getuid()
      )
    }
  }

  @Test
  func removalSpareAnEntryWhoseInodeWasSubstituted() throws {
    // given — the recorded entry is replaced by a different file at the same path.
    let stateRoot = try makeTemporaryRoot(prefix: "claw-rollback")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let target = SecretStatePaths(stateRoot: stateRoot).credentialEnvelope
    let outcome = try SecureFilePublisher().publish(Data("ours".utf8), to: target)
    try FileManager.default.removeItem(at: target)
    _ = try SecureFilePublisher().publish(Data("someone-elses".utf8), to: target)

    // when
    let removed = SecureFilePublisher.removeCreatedEntry(outcome.identity, at: target)

    // then — rollback may only ever unlink its own inode.
    #expect(removed == false)
    #expect(try Data(contentsOf: target) == Data("someone-elses".utf8))
  }
}
