import ArgumentParser
import ClawCore
import ClawSecrets
import ClawSubprocess
import ClawTestSupport
import Foundation
import Testing

@testable import clawd

@Suite
final class SecretsSealCommandTests: Sendable {
  @Test
  func sealRefusesAndLeavesStateRootUntouchedWhenTheInstanceLockIsHeld() throws {
    // given — a state root whose instance lock another clawd process already holds
    let stateRoot = try makeTemporaryRoot(prefix: "claw-seal-lock")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let paths = SecretStatePaths(stateRoot: stateRoot)
    let heldLock = try InstanceLock(path: paths.instanceLock.path)
    defer { heldLock.release() }
    let secrets = Secrets(telegramBotToken: "123:abc", llmAPIKey: "sk-secret")

    // when — sealing under the already-held lock
    let thrown = #expect(throws: ExitCode.self) {
      try SecretsCommand.Seal.sealUnderInstanceLock(secrets, stateRoot: stateRoot)
    }

    // then — it fails with the already-running code and writes neither the envelope nor the key
    #expect(thrown == ExitCode(ClawExitCode.alreadyRunning.rawValue))
    #expect(FileManager.default.fileExists(atPath: paths.runtimeEnvelope.path) == false)
    #expect(FileManager.default.fileExists(atPath: paths.key.path) == false)
  }

  @Test
  func resealReplacesOneKeyAndPreservesScrubbedAndOmittedCredentials() async throws {
    // given a file and state root owned only by this test
    let root = try makeTemporaryRoot(prefix: "claw-reseal")
    defer { try? FileManager.default.removeItem(at: root) }
    let envFile = root.appendingPathComponent("clawd.env")
    let original = [
      "CLAW_TELEGRAM_BOT_TOKEN=fixture-bot",
      "CLAW_LLM_API_KEY=old-primary",
      "CLAW_LLM_FALLBACK_API_KEY=fixture-fallback",
      "CLAW_SEARCH_API_KEY=fixture-search",
    ]
    let model = "CLAW_LLM_MODEL=test-model"
    try (original + [model]).joined(separator: "\n").write(
      to: envFile,
      atomically: true,
      encoding: .utf8
    )

    // when the owner changes the primary key, leaving the fallback blank and other keys unset
    try await seal(original, in: root, envFile: envFile)
    let scrubbed = try String(contentsOf: envFile, encoding: .utf8)
    let lines = Set(scrubbed.split(separator: "\n").map(String.init))
    try #require(
      lines == [
        "CLAW_TELEGRAM_BOT_TOKEN=",
        "CLAW_LLM_API_KEY=",
        "CLAW_LLM_FALLBACK_API_KEY=",
        "CLAW_SEARCH_API_KEY=",
        model,
      ]
    )
    try await seal(
      ["CLAW_LLM_API_KEY=new-primary", "CLAW_LLM_FALLBACK_API_KEY="],
      in: root,
      envFile: envFile
    )

    // then the owner can still read the other keys and take the instance lock
    let loaded = try EncryptedFileSecretStore(stateRoot: root).loadSecrets()
    #expect(
      loaded
        == Secrets(
          telegramBotToken: "fixture-bot",
          llmAPIKey: "new-primary",
          searchAPIKey: "fixture-search",
          llmFallbackAPIKey: "fixture-fallback"
        )
    )
    let relock = try InstanceLock(path: SecretStatePaths(stateRoot: root).instanceLock.path)
    relock.release()
  }
}

// MARK: - Isolated CLI

private extension SecretsSealCommandTests {
  func seal(_ entries: [String], in root: URL, envFile: URL) async throws {
    let bundle = Bundle(for: Self.self).bundleURL
    let products = bundle.pathExtension == "xctest" ? bundle.deletingLastPathComponent() : bundle
    let executable = products.appendingPathComponent("clawd")
    try #require(FileManager.default.isExecutableFile(atPath: executable.path))
    let environment = [
      "-i",
      "PATH=/usr/bin:/bin",
      "HOME=\(root.path)",
      "CLAW_STATE_ROOT=\(root.path)",
      "CLAW_LLM_MODEL=test-model",
      "CLAW_LLM_BASE_URL=http://127.0.0.1:9/v1",
    ]
    let arguments = [executable.path, "secrets", "seal", "--env-file", envFile.path]
    let command = SubprocessCommand(
      arguments: environment + entries + arguments,
      timeout: .seconds(30),
      captureLimit: 4_096,
      teardownGracePeriod: .seconds(1)
    )
    let result = await SwiftSubprocessRunner(executablePath: "/usr/bin/env").run(command)
    try #require(result.termination == .exited(0))
  }
}
