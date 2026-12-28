import ClawCore
import ClawGateway
import ClawLLM
import ClawTelegram
import ClawTestSupport
import Foundation
import Testing

@testable import clawd

// MARK: - Doubles

/// Stops a composition test before the heavy daemon assembly, so what reached the assembler — and
/// that every client was closed afterward — is all the test has to observe.
private struct BuildStopped: Error {}

@Suite
struct ProviderCompositionTests {
  private static let baseURLKey = "CLAW_LLM_BASE_URL"
  private static let groupChatsKey = "CLAW_GROUP_CHATS"

  private func config(
    model: String,
    baseURL: String?,
    groupChats: String? = nil
  ) throws -> AppConfig {
    let root = NSTemporaryDirectory() + "clawd-composition-" + UUID().uuidString
    var env = [AppConfig.EnvKey.stateRoot: root, AppConfig.EnvKey.llmModel: model]
    if let baseURL {
      env[Self.baseURLKey] = baseURL
    }
    if let groupChats {
      env[Self.groupChatsKey] = groupChats
    }
    return try AppConfig.load(environment: env)
  }

  private func composition(
    config: AppConfig,
    recorder: CloseRecorder,
    makeManagedStore: @escaping @Sendable (_ stateRoot: URL) -> any LLMCredentialStore,
    buildDaemon: @escaping @Sendable (
      _ builder: DaemonBuilder,
      _ stack: RosterStack,
      _ cooldown: PrimaryRouteCooldown<ContinuousClock>
    ) async throws -> DaemonRuntimeBundle
  ) throws -> RunComposition {
    var composition = RunComposition(
      config: config,
      secrets: Secrets(telegramBotToken: "token", llmAPIKey: "sk-static", searchAPIKey: nil),
      stores: try EnvironmentLoader.openStores(config: config),
      logger: TestLog.silent
    )
    composition.makeClients = {
      instrumentedClients(recorder: recorder)
    }
    composition.makeManagedStore = makeManagedStore
    composition.fetchBotIdentity = { _, _ in
      nil
    }
    composition.buildDaemon = buildDaemon
    return composition
  }

  @Test
  func groupModeWithAUsernameLessBotIdentityFailsTheBootAndClosesAll() async throws {
    // given — group mode configured, and `getMe` returned a bot with no username
    let recorder = CloseRecorder()
    var composition = try composition(
      config: config(model: "gpt-4o", baseURL: "https://api.test/v1", groupChats: "-1001234567890"),
      recorder: recorder,
      makeManagedStore: { _ in
        CompositionAcceptance.freshCredentialStore(present: false)
      },
      buildDaemon: { _, _, _ in
        Issue.record("assembly must not run when group mode has no bot identity")
        throw BuildStopped()
      }
    )
    composition.fetchBotIdentity = { _, _ in
      BotIdentity(id: 900, username: nil)
    }

    // when / then — the boot fails loudly rather than sitting in a group deaf to every mention,
    // and every already-created client is closed
    await #expect(throws: ConfigError.groupModeRequiresBotUsername) {
      try await composition.compose()
    }
    #expect(await recorder.order == [.llm, .telegram, .tool])
  }
}
