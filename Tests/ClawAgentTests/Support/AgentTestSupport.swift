import ClawTestSupport
import Foundation
import Logging

@testable import ClawAgent
@testable import ClawCore

// MARK: - Test doubles

/// Usage store recording rows; can throw a scripted error on the Nth write. A lock-guarded class,
/// not an actor: `UsageStore` is a synchronous (non-`async`) protocol, mirroring production
/// `UsageStoreGRDB` — a `Sendable` value type whose thread safety comes from GRDB's writer, not
/// actor isolation. An actor cannot satisfy a synchronous protocol requirement without crossing
/// into isolated state, which Swift 6 strict concurrency now flags at the conformance itself.
final class RecordingUsageStore: UsageStore, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedUsage: [ProviderUsage] = []
  private let failOnWrite: Int?
  private let thrown: StoreError

  var recorded: [ProviderUsage] {
    lock.lock()
    defer { lock.unlock() }
    return recordedUsage
  }

  init(failOnWrite: Int? = nil, thrown: StoreError = StoreError.unexpected("scripted")) {
    self.failOnWrite = failOnWrite
    self.thrown = thrown
  }

  func recordUsage(_ usage: ProviderUsage) throws(StoreError) {
    lock.lock()
    defer { lock.unlock() }
    if let failOnWrite, recordedUsage.count + 1 == failOnWrite {
      throw thrown
    }
    recordedUsage.append(usage)
  }

  func todayTokensAndCost(now: Date) throws(StoreError) -> (tokens: Int, costUSD: Double) {
    (0, 0)
  }

  func todayTokensAndCost(
    origins: [RunOrigin],
    now: Date
  ) throws(StoreError) -> (
    tokens: Int,
    costUSD: Double
  ) {
    (0, 0)
  }

  func costSourceMix(now: Date) throws(StoreError) -> [CostSource: Int] {
    [:]
  }

  func latestPromptUsage() throws(StoreError) -> LatestPromptUsage? {
    lock.lock()
    defer { lock.unlock() }
    return recordedUsage.last.map { last in
      LatestPromptUsage(
        promptTokens: last.promptTokens,
        runID: last.runID,
        isEstimated: last.isEstimated
      )
    }
  }
}

// MARK: - Builders

func makeCostResolver(
  priceTable: PriceTable = .empty,
  referenceUSDPerToken: Double = RunBudget.default.referenceUSDPerToken
) -> CostResolver {
  CostResolver(priceTable: priceTable, referenceUSDPerToken: referenceUSDPerToken)
}

func makeRuntime(
  provider: any LLMProvider,
  typing: any TypingIndicator = RecordingTyping(),
  drafts: any RichDraftStreaming = NoopRichDraftStreaming(),
  costResolver: CostResolver = makeCostResolver(),
  budget: RunBudget = .default,
  model: String = "gpt-4o",
  configuredReference: String? = nil,
  costPolicy: LLMCostPolicy = .metered,
  reservationPolicy: LLMInputReservationPolicy = .textOnly,
  streamingEnabled: Bool = false,
  streamingReattemptPolicy: StreamingReattemptPolicy = .bufferedWhenSafe,
  terminalValidationPolicy: StreamingTerminalValidationPolicy = .firstTerminal,
  attemptOutputLimits: AttemptOutputLimits? = nil,
  expectedWireModel: String? = nil,
  providerRoundTripAdmission: (
    @Sendable (_ context: ProviderRoundTripAdmissionContext) async -> ProviderRoundTripAdmission
  )? = nil,
  toolDispatcher: (any ToolDispatching)? = nil,
  usageStore: any UsageStore = RecordingUsageStore(),
  auditLog: any AuditLog = RecordingAuditLog(),
  providerCallIDGenerator: any ProviderCallIDGenerating = UUIDProviderCallIDGenerator(),
  logger: Logger = TestLog.silent,
  clock: any Clock<Duration> = ContinuousClock(),
  now: @escaping @Sendable () -> ContinuousClock.Instant = {
    ContinuousClock.now
  }
) -> AgentRuntime {
  AgentRuntime(
    roster: makeSingleRouteRoster(
      provider: provider,
      wireModel: model,
      configuredReference: configuredReference,
      costPolicy: costPolicy,
      reservationPolicy: reservationPolicy
    ),
    typingIndicator: typing,
    draftStreamer: drafts,
    streamingEnabled: streamingEnabled,
    attemptPolicy: AttemptRuntimePolicy(
      streamingReattemptPolicy: streamingReattemptPolicy,
      terminalValidationPolicy: terminalValidationPolicy,
      outputLimits: attemptOutputLimits,
      expectedWireModel: expectedWireModel,
      roundTripAdmission: providerRoundTripAdmission
    ),
    costResolver: costResolver,
    budget: budget,
    toolDispatcher: toolDispatcher,
    usageStore: usageStore,
    auditLog: auditLog,
    providerCallIDGenerator: providerCallIDGenerator,
    logger: logger,
    clock: clock,
    now: now
  )
}

/// A two-route runtime. The primary is an included-plan route and the fallback a metered one — the
/// pairing that makes a mis-attributed usage row visible, because a fallback charged through the
/// primary's accountant would read as a confirmed $0 under the wrong model name.
func makeRuntime(
  primary: any LLMProvider,
  fallback: (any LLMProvider)?,
  cooldown: (any PrimaryRouteCooldownTracking)? = nil,
  budget: RunBudget = .default,
  toolDispatcher: (any ToolDispatching)? = nil,
  usageStore: any UsageStore = RecordingUsageStore(),
  auditLog: any AuditLog = RecordingAuditLog(),
  clock: any Clock<Duration> = ContinuousClock()
) -> AgentRuntime {
  let primaryBinding = LLMRouteBinding(
    provider: primary,
    wireModel: "primary-wire",
    configuredReference: "primary-model",
    costPolicy: .includedPlan,
    reservationPolicy: .textOnly
  )
  let fallbackBinding = fallback.map { provider in
    LLMRouteBinding(
      provider: provider,
      wireModel: "fallback-wire",
      configuredReference: "fallback-model",
      costPolicy: .metered,
      reservationPolicy: .textOnly
    )
  }
  return AgentRuntime(
    roster: ProviderRoster(primary: primaryBinding, fallback: fallbackBinding),
    cooldown: cooldown,
    typingIndicator: RecordingTyping(),
    draftStreamer: NoopRichDraftStreaming(),
    streamingEnabled: false,
    costResolver: makeCostResolver(),
    budget: budget,
    toolDispatcher: toolDispatcher,
    usageStore: usageStore,
    auditLog: auditLog,
    clock: clock
  )
}

func requireCompleted(
  _ result: TurnResult
) throws -> (
  content: String,
  usage: ProviderUsage,
  providerState: ProviderExchangeState?
) {
  guard case .completed(let content, let usage, let providerState) = result else {
    struct Mismatch: Error, CustomStringConvertible {
      let result: TurnResult

      var description: String {
        "expected TurnResult.completed, got \(result)"
      }
    }
    throw Mismatch(result: result)
  }
  return (content, usage, providerState)
}

func requireDegraded(
  _ result: TurnResult
) throws -> (kind: DegradationKind, usage: ProviderUsage?) {
  guard case .degraded(let kind, let usage) = result else {
    struct Mismatch: Error, CustomStringConvertible {
      let result: TurnResult

      var description: String {
        "expected TurnResult.degraded, got \(result)"
      }
    }
    throw Mismatch(result: result)
  }
  return (kind, usage)
}

func makeBuildResult(
  hasPrivateDataAccess: Bool = false,
  hasPinnedLessons: Bool = false
) -> BuildResult {
  BuildResult(
    messages: [ChatMessage(role: .user, content: "go")],
    ownerNotices: [],
    hasPrivateDataAccess: hasPrivateDataAccess,
    hasPinnedLessons: hasPinnedLessons
  )
}

// MARK: - Context collaborator doubles

/// A workspace whose files are scripted per `WorkspaceFile`, including the over-cap outcome the
/// builder turns into an owner notice. Shared across the context suites — `ClawTestSupport`'s
/// `EmptyWorkspace` covers the "nothing on disk" case this one generalizes.
final class FakeWorkspace: WorkspaceReading, @unchecked Sendable {
  enum FileState {
    case present(String)
    case overCap(count: Int)

    var loadedFile: LoadedFile {
      switch self {
      case .present(let text):
        LoadedFile(outcome: .present, text: text, graphemeCount: text.count)
      case .overCap(let count):
        LoadedFile(outcome: .overCap, text: "", graphemeCount: count)
      }
    }
  }

  private let files: [WorkspaceFile: FileState]
  private let skills: [SkillDescriptor]
  private let skillWarnings: [WorkspaceWarning]

  init(
    files: [WorkspaceFile: FileState] = [:],
    skills: [SkillDescriptor] = [],
    skillWarnings: [WorkspaceWarning] = []
  ) {
    self.files = files
    self.skills = skills
    self.skillWarnings = skillWarnings
  }

  func load(file: WorkspaceFile, maxGraphemes: Int?) -> LoadedFile {
    files[file]?.loadedFile ?? .missing
  }

  func scanSkills() -> SkillScanResult {
    SkillScanResult(descriptors: skills, warnings: skillWarnings)
  }
}

/// Serves a fixed item list and records the `excludeSensitive` argument of every fetch — the one
/// input the assembly's memory taint travels through.
final class FakeMemoryStore: MemoryStore, @unchecked Sendable {
  private let items: [MemoryItem]
  private(set) var fetchRankedCalls: [Bool] = []

  init(items: [MemoryItem] = []) {
    self.items = items
  }

  func list(kind: MemoryKind?, limit: Int) throws(StoreError) -> [MemoryItem] {
    []
  }

  func get(id: Int64) throws(StoreError) -> MemoryItem? {
    nil
  }

  func fetchRanked(excludeSensitive: Bool, limit: Int) throws(StoreError) -> [MemoryItem] {
    fetchRankedCalls.append(excludeSensitive)
    return Array(items.prefix(limit))
  }
}
