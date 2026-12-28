import ClawAgent
import ClawCore
import Foundation

// MARK: - Providers

/// Scripted multi-round-trip provider: returns responses in order, records every request, then
/// throws `exhaustionError` once the script is spent. The default exhaustion is a fixed terminal
/// rejection ("unscripted round-trip"); callers that exercise a specific head/accounting failure
/// pass their own error (e.g. an empty script whose first call fails, or a tool round that succeeds
/// then fails), so one double covers plain playback, fail-only, and playback-then-fail.
public actor SequenceProvider: LLMProvider {
  private var responses: [ChatResponse]
  private let beforeResponse: @Sendable () async -> Void
  private let exhaustionError: any Error & Sendable
  public private(set) var requests: [ChatRequest] = []

  public init(
    _ responses: [ChatResponse],
    beforeResponse: @escaping @Sendable () async -> Void = {},
    then exhaustionError: any Error & Sendable = ProviderError.terminal(
      status: nil,
      message: "unscripted round-trip"
    )
  ) {
    self.responses = responses
    self.beforeResponse = beforeResponse
    self.exhaustionError = exhaustionError
  }

  public func complete(request: ChatRequest) async throws -> ChatResponse {
    requests.append(request)
    await beforeResponse()
    guard responses.isEmpty == false else {
      throw exhaustionError
    }
    return responses.removeFirst()
  }

  nonisolated public func stream(request: ChatRequest) -> LLMEventStream {
    LLMEventStream.make { _ in
      do {
        return .completed(try await self.complete(request: request))
      } catch let cause as ProviderError {
        return .failed(ProviderFailure(cause: cause, accounting: .notStarted))
      } catch {
        return .failed(
          ProviderFailure(
            cause: .terminal(status: nil, message: "scripted provider failed"),
            accounting: .notStarted
          )
        )
      }
    }
  }
}

/// Finishes a real reply only after it is cancelled: the provider that races a won deadline and
/// lands its response anyway. The response is a loser the coordinator drains, so its authoritative
/// usage survives while the owner still sees the timeout.
public struct RacedSuccessProvider: LLMProvider {
  private let response: ChatResponse

  public init(response: ChatResponse) {
    self.response = response
  }

  public func complete(request: ChatRequest) async throws -> ChatResponse {
    await suspendUntilCancelled()
    return response
  }
}

// MARK: - Turn requests

/// A turn request whose session flags and spend stay inert unless a test sets them, so a scenario
/// names only the facts it exercises.
public func makeTurnRequest(
  runID: Int64,
  sessionID: Int64,
  chatID: Int64,
  context: BuildResult,
  sessionTainted: Bool = false,
  sessionHasPrivateData: Bool = false,
  todayTokens: Int = 0,
  todayUSD: Double = 0,
  origin: RunOrigin = .interactive,
  proactiveTodayUSD: Double = 0,
  carryOver: ResumeUsage? = nil,
  mode: ChatMode = .direct,
  threadID: Int64? = nil,
  requesterUserID: Int64? = nil
) -> TurnRequest {
  TurnRequest(
    scope: TurnScope(
      runID: runID,
      sessionID: sessionID,
      chatID: chatID,
      threadID: threadID,
      mode: mode,
      origin: origin,
      requesterUserID: requesterUserID
    ),
    context: context,
    session: SessionTrust(isTainted: sessionTainted, hasPrivateData: sessionHasPrivateData),
    spend: SpendSnapshot(
      todayTokens: todayTokens,
      todayUSD: todayUSD,
      proactiveTodayUSD: proactiveTodayUSD,
      carryOver: carryOver
    ),
    progress: nil
  )
}

// MARK: - Dispatcher

/// Scripted tool dispatcher: name → outcome factory; records every dispatched call+context.
public actor ScriptedDispatcher: ToolDispatching {
  public struct Record: Sendable {
    public let call: ToolCall
    public let context: ToolDispatchContext
  }

  nonisolated public let definitions: [ToolDefinition]

  private let respond:
    @Sendable (_ call: ToolCall, _ context: ToolDispatchContext) async -> ToolDispatchOutcome

  public private(set) var records: [Record] = []

  public init(
    definitions: [ToolDefinition] = [],
    respond: @escaping @Sendable (
      _ call: ToolCall,
      _ context: ToolDispatchContext
    ) async -> ToolDispatchOutcome
  ) {
    self.definitions = definitions
    self.respond = respond
  }

  public func dispatch(call: ToolCall, context: ToolDispatchContext) async -> ToolDispatchOutcome {
    records.append(Record(call: call, context: context))
    return await respond(call, context)
  }
}

// MARK: - Audit log

/// Audit log recording events; can throw a scripted error on every write. Lock-guarded, not an
/// actor: `AuditLog` is a synchronous protocol an actor cannot satisfy without crossing into
/// isolated state, which Swift 6 strict concurrency flags at the conformance itself.
public final class RecordingAuditLog: AuditLog, @unchecked Sendable {
  private let lock = NSLock()
  private var storedEvents: [AuditEvent] = []
  private let thrown: StoreError?

  public var events: [AuditEvent] {
    lock.lock()
    defer {
      lock.unlock()
    }
    return storedEvents
  }

  public init(thrown: StoreError? = nil) {
    self.thrown = thrown
  }

  public func appendAudit(_ event: AuditEvent) throws(StoreError) {
    lock.lock()
    defer {
      lock.unlock()
    }
    if let thrown {
      throw thrown
    }
    storedEvents.append(event)
  }
}

// MARK: - Empty context collaborators

/// A workspace with nothing on disk: every file load is `.missing`, no skills. Stands in for
/// `ContextBuilder` collaborators in tests that only care about history rendering.
public struct EmptyWorkspace: WorkspaceReading {
  public init() {}

  public func load(file: WorkspaceFile, maxGraphemes: Int?) -> LoadedFile {
    .missing
  }

  public func scanSkills() -> SkillScanResult {
    SkillScanResult(descriptors: [], warnings: [])
  }
}

package typealias EmptyMemoryStore = ClawAgent.EmptyMemoryStore
package typealias EmptyRetriever = ClawAgent.EmptyRetriever
