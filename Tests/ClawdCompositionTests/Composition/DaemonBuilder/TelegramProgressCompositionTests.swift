import ClawData
import ClawMCP
import ClawSecrets
import ClawTestSupport
import ClawWorkspace
import Foundation
import GRDB
import Testing

@testable import ClawCore
@testable import ClawGateway
@testable import clawd

@Suite
struct TelegramProgressCompositionTests {
  @Test
  func composedProgressRedactsTheBootSecretUnion() async throws {
    // given — the MCP credential exists only in boot inputs, not the provider or ordinary secrets.
    let signals = ProgressCompositionSignals()
    let http = Self.makeHTTP(signals: signals)
    let provider = SecretProgressProvider()
    let fixture = try Self.makeFixture(
      http: http,
      provider: provider,
      secrets: Secrets(
        telegramBotToken: "tg-token",
        llmAPIKey: nil,
        searchAPIKey: SecretProgressProvider.rootSecret
      ),
      mcp: MCPBootInputs(
        config: try MCPConfig(servers: [
          try MCPServerConfig(name: "search", url: "https://mcp.test.invalid/mcp"),
        ]),
        credentials: ["search": .token(SecretProgressProvider.mcpSecret)],
        credentialRedactionValues: [SecretProgressProvider.mcpSecret]
      )
    )
    defer {
      provider.toolRound.open()
      provider.finish.open()
      try? FileManager.default.removeItem(at: fixture.builder.config.stateRoot)
    }
    let claim = try Self.claim(fixture.builder)
    let runID = try #require(claim.runID)
    let sessionID = try #require(claim.sessionID)
    let trigger = try #require(claim.triggerMessageID)
    let turn = Task {
      try await fixture.runner.run(
        runID: runID,
        sessionID: sessionID,
        chatID: 7,
        triggerMessageID: trigger
      )
    }

    // when — observe each stage before answer replacement can erase the evidence.
    let explanationSeen = await signals.secretExplanation.waitUntilOpen()
    provider.toolRound.open()
    let previewSeen = await signals.secretPreview.waitUntilOpen()
    provider.finish.open()
    try await turn.value

    // then
    #expect(explanationSeen && previewSeen)
    let frames = await signals.secretFrames
    let replacement = SecretRedactor.replacement
    #expect(
      frames.contains {
        $0.contains("Root \(replacement); MCP \(replacement)")
      }
    )
    #expect(
      frames.contains {
        $0.contains("preview: \(replacement)")
      }
    )
    #expect(
      frames.allSatisfy {
        !$0.contains(SecretProgressProvider.rootSecret)
      }
    )
    #expect(
      frames.allSatisfy {
        !$0.contains(String(SecretProgressProvider.mcpSecret.prefix(40)))
      }
    )
  }
}

// MARK: - Production Composition

private extension TelegramProgressCompositionTests {
  static func makeHTTP(signals: ProgressCompositionSignals) -> ScriptedHTTPExecutor {
    ScriptedHTTPExecutor(
      (0..<100).map { _ in
        .responding { request in
          try await signals.observe(request)
          return HTTPResult(
            statusCode: 200,
            headers: [:],
            body: request.url.hasSuffix("/sendRichMessage")
              ? Data(#"{"ok":true,"result":{"message_id":900,"chat":{"id":7}}}"#.utf8)
              : Data(#"{"ok":true,"result":true}"#.utf8)
          )
        }
      }
    )
  }

  static func makeFixture(
    http: ScriptedHTTPExecutor,
    provider: any LLMProvider,
    secrets: Secrets,
    mcp: MCPBootInputs
  ) throws -> (
    builder: DaemonBuilder,
    runner: TurnRunner,
    consumers: DaemonBuilder.RunnerConsumers
  ) {
    var environment = CompositionAcceptanceHarness.validEnv()
    environment[AppConfig.EnvKey.allowlist] = "7"
    environment[AppConfig.EnvKey.llmStreaming] = "true"
    environment[AppConfig.EnvKey.telegramProgress] = "true"
    let config = try AppConfig.load(environment: environment)
    let builder = try CompositionAcceptance.makeBuilder(
      http: http,
      config: config,
      secrets: secrets,
      mcp: mcp
    )
    try builder.stores.allowlist.seedAllowlist(userIDs: Array(config.allowlist))
    let roster = makeSingleRouteRoster(provider: provider, wireModel: config.llm.route.wireModel)
    let cooldown = PrimaryRouteCooldown(longSeconds: 900, clock: ContinuousClock())
    let workspace = FileSystemWorkspace(root: EnvironmentLoader.workspaceRoot(config: config))
    let sandbox = SandboxBootstrapResult(
      backend: nil,
      maintenance: nil,
      health: nil,
      unavailableReason: nil
    )
    let costs = CostResolver.configured(by: config)
    let stack = builder.makeAgentStack(
      roster: roster,
      cooldown: cooldown,
      workspace: workspace,
      costResolver: costs,
      sandbox: sandbox,
      mcpTools: [],
      presentationClock: ScriptedClock.compressed(parkingAt: .seconds(1)),
      journal: nil
    )
    let coordination = DaemonBuilder.TurnCoordination()
    let consumers = builder.makeRunnerConsumers(
      coordination: coordination,
      agentStack: stack,
      roster: roster,
      cooldown: cooldown,
      costResolver: costs,
      workspace: workspace,
      sandbox: sandbox,
      mcpCatalog: .empty,
      coder: CoderComposition(service: nil, tools: [], checks: []),
      learning: nil,
      journal: nil
    )
    let runner = builder.makeTurnRunner(
      coordination: coordination,
      agentStack: stack,
      costPolicy: roster.primary.costPolicy,
      imageCache: ImageCache(),
      freezeLearningSurface: { _, _ in },
      journal: nil
    )
    return (builder, runner, consumers)
  }
}

// MARK: - Durable Runs

private extension TelegramProgressCompositionTests {
  static func claim(_ builder: DaemonBuilder) throws -> ClaimResult {
    try builder.stores.sessionMessages.claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: SessionKey.telegramDM(chatID: 7),
        chatID: 7,
        userID: 7,
        text: "hello",
        isEdited: false,
        journalAdmission: nil,
        ts: Date()
      )
    )
  }
}

// MARK: - Unmanaged Boundaries

private actor ProgressCompositionSignals {
  nonisolated let secretExplanation = AsyncGate()
  nonisolated let secretPreview = AsyncGate()
  private(set) var secretFrames: [String] = []

  func observe(_ request: HTTPRequest) throws {
    let body = try JSONSerialization.jsonObject(with: request.body ?? Data())
    guard let fields = body as? [String: Any] else {
      return
    }
    if request.url.hasSuffix("/sendRichMessageDraft") {
      let richMessage = fields["rich_message"] as? [String: Any]
      let markdown = richMessage?["markdown"] as? String ?? ""
      if markdown.contains("Root ") || markdown.contains("preview:") {
        secretFrames.append(markdown.replacingOccurrences(of: "\\", with: ""))
      }
      if markdown.contains("Root ") {
        secretExplanation.open()
      }
      if markdown.contains("preview:") {
        secretPreview.open()
      }
    }
  }
}

// MARK: - Secret Progress Script

private actor SecretProgressProvider: LLMProvider {
  static let rootSecret = "ordinary-root-progress-secret"
  static let mcpSecret = "mcp-only-" + String(repeating: "credential", count: 20)
  nonisolated let toolRound = AsyncGate()
  nonisolated let finish = AsyncGate()
  private var calls = 0

  func complete(request: ChatRequest) async -> ChatResponse {
    await finish.wait()
    return okResponse()
  }

  nonisolated func stream(request: ChatRequest) -> LLMEventStream {
    LLMEventStream.make { sink in
      await self.play(sink)
    }
  }
}

// MARK: - Secret Progress Rounds

private extension SecretProgressProvider {
  func play(_ sink: LLMEventSink) async -> LLMStreamTermination {
    calls += 1
    if calls > 1 {
      await finish.wait()
      return .completed(okResponse())
    }
    do {
      try await sink.sendProgress(
        LLMProgressEvent(
          itemID: "secrets",
          kind: .commentary,
          text: .replace("Root \(Self.rootSecret); MCP \(Self.mcpSecret)")
        )
      )
      try await sink.sendProgress(
        LLMProgressEvent(itemID: "secrets", kind: .commentary, text: .complete)
      )
      await toolRound.wait()
      return .completed(
        toolCallResponse([
          ToolCall(
            id: "query",
            name: "web_search",
            argumentsJSON: "{\"query\":\"preview: \(Self.mcpSecret)\"}"
          ),
        ])
      )
    } catch {
      return .cancelled(.mayHaveStarted(observing: 0))
    }
  }
}
