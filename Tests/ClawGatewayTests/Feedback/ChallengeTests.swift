import ClawAgent
import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData
@testable import ClawGateway
@testable import ClawTelegram

@Suite
struct ChallengeTests {
  @Test(arguments: [
    """
    "forward_origin": {
      "type": "hidden_user", "date": 1900000000, "sender_user_name": "Original sender"
    },
    "text": "Third-party content"
    """,
    """
    "document": {"file_id": "document-id"},
    "caption": "Media caption"
    """,
  ])
  func forwardedTextAndCaptionsLeaveTheChallengeForOriginalOwnerText(
    messageFields: String
  ) async throws {
    // given
    let env = try ChallengeEnvironment.make()
    try await env.openChallenge(nonce: "original-text-only")
    let challenge = try #require(
      try env.learning.liveChallenge(ownerUserID: env.ownerID, chatID: env.chatID)
    )
    let json = """
      {
        "update_id": 2,
        "message": {
          "message_id": 200,
          "from": {"id": \(env.ownerID)},
          "chat": {"id": \(env.chatID), "type": "private"},
          \(messageFields)
        }
      }
      """
    let update = try JSONDecoder().decode(TUpdate.self, from: Data(json.utf8)).toRawUpdate()

    // when
    let outcome = await env.router.handle(rawUpdate: update)

    // then
    #expect(outcome == .processed)
    #expect(try env.eventCount() == 0)
    #expect(try env.feedbackRevision() == 0)
    let remaining = try env.learning.liveChallenge(ownerUserID: env.ownerID, chatID: env.chatID)
    #expect(remaining?.id == challenge.id)

    // when
    let correction = "Report the price change."
    let original = await env.router.handle(
      rawUpdate: textUpdate(id: 3, from: env.ownerID, text: correction)
    )

    // then
    #expect(original == .processed)
    #expect(try env.eventPayloads() == [correction])
    #expect(try env.feedbackRevision() == 1)
    #expect(try env.learning.liveChallenge(ownerUserID: env.ownerID, chatID: env.chatID) == nil)
  }
}

// MARK: - Fixtures

private struct ChallengeEnvironment {
  let queue: DatabaseQueue
  let learning: ScheduledLearningStoreGRDB
  let state: JobLearningState
  let jobID: Int64
  let ownerID: Int64
  let chatID: Int64
  let clock: ManualClock
  let router: MessageRouter

  var now: Date {
    clock.now
  }

  static func make() throws -> ChallengeEnvironment {
    let queue = try TestDatabase.make()
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    let ownerID: Int64 = 42
    let jobs = ScheduledJobStoreGRDB(writer: queue, learningEnabled: true)
    let job = try jobs.create(
      NewScheduledJob(
        ownerChatID: ownerID,
        label: "challenge",
        prompt: "Summarize updates",
        recurrence: nil,
        timezone: "UTC",
        nextOccurrence: now
      ),
      now: now
    )
    let learning = ScheduledLearningStoreGRDB(writer: queue)
    let state = try TestLearningFixtures(writer: queue).seedArmedJob(jobID: job.id, now: now)
    let allowlist = AllowlistStoreGRDB(writer: queue)
    try allowlist.seedAllowlist(userIDs: [ownerID])
    let access = AccessControl(allowlist: allowlist, groupChats: [])
    let transport = RecordingTransport()
    let processed = ProcessedUpdateStoreGRDB(writer: queue)
    let clock = ManualClock(startAt: now)
    let pokes = PokeRecorder()
    let logs = RecordingLogCapture()
    let logger = logs.logger()
    let challenges = FeedbackChallengeHandler(
      replies: ReplySender(processed: processed, delivery: transport, logger: logger),
      learning: learning,
      notifyOutbox: {
        pokes.record()
      },
      now: {
        clock.now
      }
    )
    let callbacks = FeedbackCallbackHandler(
      replies: ReplySender(processed: processed, delivery: transport, logger: logger),
      accessControl: access,
      learning: learning,
      audit: AuditLogGRDB(writer: queue),
      callbacks: transport,
      challenges: challenges,
      now: {
        clock.now
      },
      logger: logger
    )
    let turns = FakeTurnRunner()
    let router = MessageRouter(
      processed: processed,
      sessionMessages: SessionMessageStoreGRDB(writer: queue),
      commands: CommandStoreGRDB(writer: queue),
      memory: MemoryStoreGRDB(writer: queue),
      memoryCommands: MemoryCommandStoreGRDB(writer: queue),
      pendingConfirmations: PendingConfirmationRegistry(),
      botIdentity: BotIdentity(id: 900, username: "claw_bot"),
      accessControl: access,
      delivery: transport,
      turnRunner: turns,
      imageCache: ImageCache(),
      lanes: SessionLaneRegistry(),
      schedule: makeIdleScheduleSurface(writer: queue),
      feedbackCallbacks: callbacks,
      feedbackChallenges: challenges,
      coordinator: ApprovalCoordinator(),
      journalCapture: nil,
      notifyJournal: {},
      journal: nil,
      doctor: StubDoctorReporter(),
      now: {
        clock.now
      },
      logger: logger
    )
    return ChallengeEnvironment(
      queue: queue,
      learning: learning,
      state: state,
      jobID: job.id,
      ownerID: ownerID,
      chatID: ownerID,
      clock: clock,
      router: router
    )
  }
}

// MARK: - Challenge Fixtures

private extension ChallengeEnvironment {
  func target(nonce: String, expiresAt: Date) -> NewFeedbackTarget {
    NewFeedbackTarget(
      nonce: nonce,
      jobID: jobID,
      epoch: state.epoch,
      subjectKind: .run,
      subjectDigest: "41",
      allowedActions: [.resultCorrection],
      ownerUserID: ownerID,
      chatID: chatID,
      expiresAt: expiresAt
    )
  }

  func callback(target: NewFeedbackTarget, updateID: Int64) -> RawUpdate {
    RawUpdate(
      updateID: updateID,
      message: nil,
      editedMessage: nil,
      callback: RawCallback(
        callbackID: "challenge-\(updateID)",
        fromUserID: ownerID,
        chatID: chatID,
        messageID: 100,
        data: FeedbackKeyboard.callbackData(nonce: target.nonce, action: .resultCorrection)
      )
    )
  }

  func openChallenge(nonce: String, expiresAt: Date? = nil) async throws {
    let target = target(nonce: nonce, expiresAt: expiresAt ?? now.addingTimeInterval(3_600))
    try TestLearningFixtures(writer: queue).seedTargets([target])
    let outcome = await router.handle(rawUpdate: callback(target: target, updateID: 1))
    #expect(outcome == .processed)
    #expect(try learning.liveChallenge(ownerUserID: ownerID, chatID: chatID) != nil)
  }

  func eventCount() throws -> Int {
    try rowCount(table: "feedback_events")
  }

  func rowCount(table: String) throws -> Int {
    try queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1
    }
  }

  func feedbackRevision() throws -> Int64 {
    try queue.read { db in
      try Int64.fetchOne(
        db,
        sql: "SELECT feedback_revision FROM job_learning_state WHERE job_id = ?",
        arguments: [jobID]
      ) ?? -1
    }
  }

  func eventPayloads() throws -> [String] {
    try queue.read { db in
      try String.fetchAll(db, sql: "SELECT payload FROM feedback_events ORDER BY event_id")
    }
  }
}

private final class PokeRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var recorded = 0

  func record() {
    lock.lock()
    defer { lock.unlock() }
    recorded += 1
  }
}
