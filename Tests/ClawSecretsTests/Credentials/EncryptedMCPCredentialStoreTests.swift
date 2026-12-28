import ClawCore
import Crypto
import Foundation
import Testing

@testable import ClawSecrets

@Suite
struct EncryptedMCPCredentialStoreTests {
  @Test
  func bootSnapshotRedactsConfiguredRepointedAndOrphanedTokens() throws {
    // given
    let stateRoot = try makeSealedRoot(prefix: "claw-mcp-credentials")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let store = EncryptedMCPCredentialStore(stateRoot: stateRoot)
    let configured = try makeServer()
    let repointed = try makeServer(name: "repointed", url: "https://old.example/mcp")
    let retired = try makeServer(name: "retired", url: "https://retired.example/mcp")
    try store.save(token: "configured-token", for: configured)
    try store.save(token: "repointed-token", for: repointed)
    try store.save(token: "retired-token", for: retired)

    // when
    let snapshot = try store.loadSnapshot(servers: [
      configured,
      try makeServer(name: "repointed", url: "https://new.example/mcp"),
    ])

    // then
    #expect(snapshot.outcomes["linear"] == .token("configured-token"))
    #expect(snapshot.outcomes["repointed"] == .boundToDifferentURL)
    #expect(
      Set(snapshot.redactionValues) == ["configured-token", "repointed-token", "retired-token"]
    )
  }

  // MARK: - URL binding

  @Test
  func aTokenSetForAnotherURLIsReportedAsBoundElsewhereRatherThanReturned() throws {
    // given — the server was re-pointed after its token was issued.
    let stateRoot = try makeSealedRoot(prefix: "claw-mcp-credentials")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let store = EncryptedMCPCredentialStore(stateRoot: stateRoot)
    try store.save(
      token: "issued-for-old-host",
      for: try makeServer(url: "https://old.example/mcp")
    )

    // when
    let loaded = try store.load(server: try makeServer(url: "https://new.example/mcp"))

    // then — the new host must never receive a credential minted for the old one.
    #expect(loaded == .boundToDifferentURL)
    #expect(loaded.token == nil)
  }

  @Test
  func aFailedPublicationLeavesThePreviousTokenWhole() throws {
    // given — the same crash-safe publication the provider map rides, proven to be wired up here
    // too: a failure before the commit must leave a usable token behind.
    let stateRoot = try makeSealedRoot(prefix: "claw-mcp-credentials")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let server = try makeServer()
    let store = EncryptedMCPCredentialStore(stateRoot: stateRoot)
    try store.save(token: "incumbent-token", for: server)
    let settled = try Data(contentsOf: mcpEnvelopeURL(in: stateRoot))

    // when
    let failing = EncryptedMCPCredentialStore(
      stateRoot: stateRoot,
      publisher: SecureFilePublisher(
        failpoint: SecureFilePublisher.Failpoint(
          .commit,
          on: SecretStatePaths.mcpCredentialEnvelopeName
        )
      )
    )

    // then — `.publicationFailed`, not `.commitUncertain`: nothing claimed the name, so the owner
    // still has the token they had.
    #expect(throws: CredentialStoreError.publicationFailed) {
      try failing.save(token: "doomed-token", for: server)
    }
    #expect(try Data(contentsOf: mcpEnvelopeURL(in: stateRoot)) == settled)
    #expect(try store.load(server: server) == .token("incumbent-token"))
  }

  // MARK: - Concurrency

  @Test
  func concurrentSavesForDifferentServersAllSurvive() async throws {
    // given — every save republishes the whole map, so two interleaved read-modify-write cycles
    // would drop one another's record. The store's lock is what stops that.
    let stateRoot = try makeSealedRoot(prefix: "claw-mcp-credentials")
    defer { try? FileManager.default.removeItem(at: stateRoot) }
    let store = EncryptedMCPCredentialStore(stateRoot: stateRoot)
    let servers = try (0..<8).map { index in
      try makeServer(name: "server\(index)", url: "https://server\(index).example/mcp")
    }

    // when
    await withTaskGroup(of: Void.self) { group in
      for server in servers {
        group.addTask {
          try? store.save(token: "token-for-\(server.name)", for: server)
        }
      }
    }

    // then
    for server in servers {
      #expect(try store.load(server: server) == .token("token-for-\(server.name)"))
    }
  }
}

// MARK: - Fixtures

private extension EncryptedMCPCredentialStoreTests {
  func makeServer(
    name: String = "linear",
    url: String = "https://mcp.example/mcp"
  ) throws -> MCPServerConfig {
    try MCPServerConfig(name: name, url: url)
  }
}
