import ClawAgent
import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData
@testable import ClawGateway

/// A bound run answers against the exact lesson set its fire froze, or it does not run at all.
///
/// Substituting the job's current set — or running on lessons that belong to another job — would
/// evaluate a hypothesis the binding never froze, and every later decision reads that evidence.
@Suite
struct PinnedLessonTests {
  @Test
  func aBindingThatNamesAnotherJobFailsTheRunBeforeDispatch() async throws {
    // given — a second job holding the identical lessons, so the digest alone still resolves
    let env = try PinnedLessonEnvironment.make()
    let pinned = try env.pinStableSet(["Report only price changes."])
    let fired = try env.fireBoundRun()
    let otherJobID = try env.armSecondJob(holding: pinned)
    try env.rebindJob(runID: fired.runID, to: otherJobID)

    // when
    try await env.runner.run(
      runID: fired.runID,
      sessionID: fired.sessionID,
      chatID: env.chatID,
      triggerMessageID: fired.triggerMessageID
    )

    // then — the run fails on the identity the digest cannot carry, before any provider call
    #expect(await env.provider.callCount == 0)
    #expect(try env.runState(runID: fired.runID) == .failed)
  }
}

// MARK: - Fixture

private extension ChatRequest {
  /// The whole assembled prompt as the provider receives it.
  var renderedContext: String {
    messages.map(\.content.text).joined(separator: "\n")
  }
}

/// A migrated database holding one armed scheduled job, the real fire path that binds its runs, and
/// a `TurnRunner` wired to the same learning store the daemon composes.
private struct PinnedLessonEnvironment {
  let queue: DatabaseQueue
  let runner: TurnRunner
  let provider: StubLLMProvider
  let jobs: ScheduledJobStoreGRDB
  let jobID: Int64
  let chatID: Int64
  let now: Date

  /// Builds a persisted scheduled run with controllable pinned-lesson reads.
  ///
  /// - Parameters:
  ///   - responseContent: The provider's scripted answer for the run.
  ///   - makeFeedbackNonce: Creates feedback identities for the fixture's deliveries.
  ///   - wiring: Wraps the real learning store, or returns nil to model a disarmed daemon.
  ///     A wrapper can expose unreadable lessons that the schema prevents storing directly.
  /// - Returns: The run's stores, runtime, and frozen identities.
  /// - Throws: A fixture preparation error if the persisted environment cannot be created.
  static func make(
    responseContent: String = "done",
    makeFeedbackNonce: @escaping @Sendable () -> String = {
      OpaqueNonce.generate()
    },
    learning wiring: (_ store: ScheduledLearningStoreGRDB) -> (any ScheduledLearningStore)? = {
      store in
      store
    }
  ) throws -> PinnedLessonEnvironment {
    let queue = try TestDatabase.make()
    let chatID: Int64 = 777
    let now = Date(timeIntervalSince1970: 1_782_000_600)

    let jobs = ScheduledJobStoreGRDB(writer: queue, learningEnabled: true)
    let job = try jobs.create(
      NewScheduledJob(
        ownerChatID: chatID,
        label: "digest",
        prompt: "Summarize my unread items",
        recurrence: nil,
        timezone: "Europe/Berlin",
        nextOccurrence: now
      ),
      now: now
    )
    let learning = ScheduledLearningStoreGRDB(writer: queue)
    _ = try TestLearningFixtures(writer: queue).seedArmedJob(jobID: job.id, now: now)

    let sessionMessages = SessionMessageStoreGRDB(writer: queue)
    let usage = UsageStoreGRDB(writer: queue)
    let audit = AuditLogGRDB(writer: queue)
    let provider = StubLLMProvider(
      .respond(
        ChatResponse(
          content: responseContent,
          finishReason: "stop",
          usage: ChatUsage(promptTokens: 10, completionTokens: 5, totalTokens: 15),
          costFromProvider: 0.0021
        )
      )
    )
    let runner = TurnRunner(
      sessionMessages: sessionMessages,
      runs: RunStoreGRDB(writer: queue),
      usageStore: usage,
      audit: audit,
      agent: AgentRuntime(
        roster: makeSingleRouteRoster(provider: provider, wireModel: "gpt-4o"),
        typingIndicator: NoopTyping(),
        draftStreamer: NoopRichDraftStreaming(),
        streamingEnabled: false,
        costResolver: CostResolver(
          priceTable: .empty,
          referenceUSDPerToken: RunBudget.default.referenceUSDPerToken
        ),
        budget: .default,
        usageStore: usage,
        auditLog: audit,
        clock: ContinuousClock()
      ),
      contextBuilder: ContextBuilder(
        systemPrompt: SystemPrompt.minimal,
        proactiveSystemPrompt: "proactive policy",
        workspace: EmptyWorkspace(),
        memoryStore: EmptyMemoryStore(),
        retriever: EmptyRetriever(),
        budget: .default,
        journalFiles: nil,
        journalPolicy: .disabled,
        now: {
          now
        }
      ),
      imageCache: ImageCache(),
      notifyOutbox: {},
      now: {
        now
      },
      learning: wiring(learning),
      makeFeedbackNonce: makeFeedbackNonce,
      parker: InertApprovalParker(coordinator: ApprovalCoordinator()),
      approvalExpirySeconds: testApprovalExpirySeconds,
      journalCapture: nil,
      notifyJournal: {},
      logger: TestLog.silent
    )

    return PinnedLessonEnvironment(
      queue: queue,
      runner: runner,
      provider: provider,
      jobs: jobs,
      jobID: job.id,
      chatID: chatID,
      now: now
    )
  }

  /// Stores a set for this job and makes it the job's stable pointer, which is what the next fire
  /// binds against.
  func pinStableSet(_ lessons: [String]) throws -> LessonSet {
    let set = try LessonSet.canonical(jobID: jobID, lessons: lessons)
    try insert(set)
    try queue.write { db in
      try db.execute(
        sql: "UPDATE job_learning_state SET stable_lesson_set_digest = ? WHERE job_id = ?",
        arguments: [set.digest.rawValue, jobID]
      )
    }
    return set
  }

  /// A second armed job holding byte-identical lessons — and therefore the identical digest, which
  /// is what makes a digest-only identity check pass across jobs.
  func armSecondJob(holding set: LessonSet) throws -> Int64 {
    let other = try jobs.create(
      NewScheduledJob(
        ownerChatID: chatID,
        label: "other",
        prompt: "Summarize my unread items",
        recurrence: nil,
        timezone: "Europe/Berlin",
        nextOccurrence: now
      ),
      now: now
    )
    _ = try TestLearningFixtures(writer: queue).seedArmedJob(jobID: other.id, now: now)
    try insert(try LessonSet.canonical(jobID: other.id, lessons: set.lessons))
    return other.id
  }

  func rebindJob(runID: Int64, to jobID: Int64) throws {
    try queue.write { db in
      try db.execute(
        sql: "UPDATE run_learning_bindings SET job_id = ? WHERE run_id = ?",
        arguments: [jobID, runID]
      )
    }
  }

  func fireBoundRun() throws -> ClaimedFire {
    guard case .fired(let fired) = try jobs.fireNow(jobID: jobID, now: now) else {
      throw StoreError.unexpected("job \(jobID) refused to fire")
    }
    return fired
  }

  func runState(runID: Int64) throws -> RunState? {
    try queue.read { db in
      try String.fetchOne(db, sql: "SELECT state FROM runs WHERE id = ?", arguments: [runID])
        .flatMap(RunState.init(rawValue:))
    }
  }

  private func insert(_ set: LessonSet) throws {
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT OR IGNORE INTO lesson_sets(job_id, digest, schema_version, canonical_bytes,
            source, created_at)
          VALUES (?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          set.jobID,
          set.digest.rawValue,
          set.schemaVersion,
          set.canonicalBytes,
          LessonSetSource.reflectorCandidate.rawValue,
          EpochSecondCodec.epoch(now),
        ]
      )
    }
  }
}

// MARK: - Feedback Target Fixtures

private extension FeedbackTarget {
  var newTarget: NewFeedbackTarget {
    NewFeedbackTarget(
      nonce: nonce,
      jobID: jobID,
      epoch: epoch,
      subjectKind: subjectKind,
      subjectDigest: subjectDigest,
      allowedActions: allowedActions,
      ownerUserID: ownerUserID,
      chatID: chatID,
      expiresAt: expiresAt
    )
  }
}
