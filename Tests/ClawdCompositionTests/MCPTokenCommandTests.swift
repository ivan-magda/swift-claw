import ArgumentParser
import ClawCore
import ClawSecrets
import ClawSubprocess
import ClawTestSupport
import Foundation
import Testing

@testable import clawd

/// `clawd mcp set-token` / `clear-token` write the same state root the daemon boots from, so both
/// hold its single-instance lock: the daemon reads MCP credentials once at boot, and a token
/// rewritten under a running daemon would be a change nothing picks up.
@Suite
struct MCPTokenCommandTests {
  @Test
  func setTokenRefusesWhileTheInstanceLockIsHeldAndStoresNothing() throws {
    // given — a running daemon (or another mutating command) owns the state root.
    let stateRoot = try makeTokenStateRoot()
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let context = try makeContext(stateRoot: stateRoot)
    let heldLock = try InstanceLock(path: SecretStatePaths(stateRoot: stateRoot).instanceLock.path)
    defer { heldLock.release() }

    // when
    let thrown = #expect(throws: ExitCode.self) {
      try MCPCommand.setToken("mcp-token", server: "linear", context: context)
    }

    // then — the daemon's own already-running code, so a supervisor treats it as non-retryable.
    #expect(thrown == ExitCode(ClawExitCode.alreadyRunning.rawValue))
    #expect(FileManager.default.fileExists(atPath: envelopePath(in: stateRoot)) == false)
  }
}

// MARK: - Fixtures

private extension MCPTokenCommandTests {
  /// A state root as `secrets seal` leaves it: the runtime key exists, so the token map has
  /// something to seal under.
  func makeTokenStateRoot() throws -> URL {
    let stateRoot = try makeTemporaryRoot(prefix: "claw-mcp-token")
    try EncryptedFileSecretStore.seal(
      Secrets(telegramBotToken: "123:abc", llmAPIKey: nil),
      stateRoot: stateRoot
    )
    return stateRoot
  }

  func makeServer(
    name: String = "linear",
    url: String = "https://mcp.example/mcp"
  ) throws -> MCPServerConfig {
    try MCPServerConfig(name: name, url: url)
  }

  func makeContext(
    stateRoot: URL,
    url: String = "https://mcp.example/mcp"
  ) throws -> MCPCommandContext {
    MCPCommandContext(
      stateRoot: stateRoot,
      config: try MCPConfig(servers: [try makeServer(url: url)])
    )
  }

  func envelopePath(in stateRoot: URL) -> String {
    SecretStatePaths(stateRoot: stateRoot).mcpCredentialEnvelope.path
  }
}
