import ClawSecrets
import ClawSubprocess
import Foundation
import Testing

@testable import ClawAuth

/// Acquire the same instance lock as the daemon for this login.
struct RealInstanceLocking: AuthMutationLocking {
  let path: String

  func acquire() throws -> AuthMutationLease {
    let lock: InstanceLock
    do {
      lock = try InstanceLock(path: path)
    } catch InstanceLock.LockError.alreadyLocked {
      throw AuthMutationLockFailure.held
    } catch {
      throw AuthMutationLockFailure.unavailable(detail: "\(error)")
    }

    return AuthMutationLease {
      lock.release()
    }
  }
}

/// What the state root looks like from outside the workflow. A held-lock case that asserted only on
/// the workflow's own log would be believed by a workflow that had written the files anyway.
private func encryptedArtifacts(in world: AuthWorld) -> [Bool] {
  let manager = FileManager.default
  return [
    manager.fileExists(atPath: world.paths.key.path),
    manager.fileExists(atPath: world.paths.runtimeEnvelope.path),
    manager.fileExists(atPath: world.paths.credentialEnvelope.path),
  ]
}

@Suite
struct AuthLockingTests {
  @Test
  func loginWaitsForTheDaemonToStopAndThenProceeds() async throws {
    try await withAuthWorld("auth-lock-login") { world in
      // given — a daemon holds the state root's instance lock
      let daemon = try InstanceLock(path: world.paths.instanceLock.path)
      world.mutationLock = RealInstanceLocking(path: world.paths.instanceLock.path)
      let workflow = world.loginWorkflow()

      // when
      let blocked = await workflow.login()

      // then
      #expect(blocked.exit == .commandFailure)
      #expect(encryptedArtifacts(in: world) == [false, false, false])

      // when — the daemon stops
      daemon.release()
      let allowed = await workflow.login()

      // then
      #expect(allowed.exit == .success)
      #expect(encryptedArtifacts(in: world) == [true, true, true])
      let nextDaemon = try InstanceLock(path: world.paths.instanceLock.path)
      nextDaemon.release()
    }
  }
}
