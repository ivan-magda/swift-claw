import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

@Suite
struct FeedbackCallbackTests {
  @Test
  func allowlistRunsBeforeParsingAndEveryAuthRungFailsClosed() async throws {
    // given — every case reaches a distinct auth branch before atomic consumption
    let cases: [FeedbackAuthFailure] = [
      .forbidden,
      .malformed,
      .unknown,
      .ownerMismatch,
      .groupChat,
      .actionMismatch,
      .guessableTargetID,
    ]
    var neutralToasts: [String?] = []

    for failure in cases {
      let env = try FeedbackCallbackEnvironment.make(allowed: failure.allowedUsers)
      let target = env.target(
        nonce: "opaque-feedback-nonce",
        signal: .resultUseful,
        subject: "subject-digest"
      )
      try TestLearningFixtures(writer: env.queue).seedTargets([target])
      let callback = failure.callback(target: target)

      // when
      let outcome = await env.handler.handle(callback, updateID: 10)

      // then — bypassing the named rung would consume the real target or classify it differently
      #expect(outcome == .processed)
      #expect(try env.eventCount() == 0)
      #expect(try env.learning.feedbackTarget(nonce: target.nonce)?.consumedAt == nil)
      let audit = try #require(env.handlerAudit.events.last)
      #expect(audit.action == .learningFeedback)
      #expect(audit.decision == failure.decision)
      let answers = await env.callbacks.answeredCallbacks
      #expect(answers.count == 1)
      neutralToasts.append(answers.first?.text)
    }

    #expect(Set(neutralToasts).count == 1)
    #expect(neutralToasts.first == "This action is no longer available.")
  }

  @Test
  func validTapClaimsOnceAndConsumedNonceCannotAppendTwice() async throws {
    // given
    let env = try FeedbackCallbackEnvironment.make()
    let target = env.target(nonce: "single-use", signal: .resultUseful, subject: "41")
    try TestLearningFixtures(writer: env.queue).seedTargets([target])
    let callback = env.callback(
      data: FeedbackKeyboard.callbackData(nonce: target.nonce, action: .resultUseful)
    )

    // when — one transport replay, then a distinct update tapping the consumed nonce
    let first = await env.handler.handle(callback, updateID: 7)
    let replay = await env.handler.handle(callback, updateID: 7)
    let secondTap = await env.handler.handle(callback, updateID: 8)

    // then — claiming inside the store too would make the first valid tap a duplicate
    #expect(first == .processed)
    #expect(replay == .skipped)
    #expect(secondTap == .processed)
    #expect(try env.eventCount() == 1)
    #expect(try env.feedbackRevision() == 1)
    #expect(try env.processedCount() == 2)
    let answers = await env.callbacks.answeredCallbacks
    #expect(answers.count == 2)
    #expect(answers.first?.text == "Feedback recorded.")
    #expect(answers.last?.text == "This action is no longer available.")
    #expect(try env.eventTransportUpdateIDs() == [7])
  }
}

private enum FeedbackAuthFailure {
  case forbidden
  case malformed
  case unknown
  case ownerMismatch
  case groupChat
  case actionMismatch
  case guessableTargetID

  var allowedUsers: [Int64] {
    switch self {
    case .ownerMismatch:
      [42, 43]
    case .forbidden, .malformed, .unknown, .groupChat, .actionMismatch, .guessableTargetID:
      [42]
    }
  }

  var decision: String {
    switch self {
    case .forbidden:
      "forbidden"
    case .malformed:
      "malformed"
    case .unknown, .guessableTargetID:
      "unknown"
    case .ownerMismatch:
      "owner_mismatch"
    case .groupChat:
      "chat_mismatch"
    case .actionMismatch:
      "action_mismatch"
    }
  }

  func callback(target: NewFeedbackTarget) -> RawCallback {
    let useful = FeedbackKeyboard.callbackData(nonce: target.nonce, action: .resultUseful)
    switch self {
    case .forbidden:
      return RawCallback(
        callbackID: "forbidden",
        fromUserID: 999,
        chatID: 999,
        messageID: 1,
        data: "fb:malformed"
      )
    case .malformed:
      return RawCallback(
        callbackID: "malformed",
        fromUserID: 42,
        chatID: 42,
        messageID: 1,
        data: "fb:malformed"
      )
    case .unknown:
      return RawCallback(
        callbackID: "unknown",
        fromUserID: 42,
        chatID: 42,
        messageID: 1,
        data: FeedbackKeyboard.callbackData(nonce: "missing", action: .resultUseful)
      )
    case .ownerMismatch:
      return RawCallback(
        callbackID: "owner",
        fromUserID: 43,
        chatID: 43,
        messageID: 1,
        data: useful
      )
    case .groupChat:
      return RawCallback(
        callbackID: "group",
        fromUserID: 42,
        chatID: -1_000,
        messageID: 1,
        data: useful
      )
    case .actionMismatch:
      return RawCallback(
        callbackID: "action",
        fromUserID: 42,
        chatID: 42,
        messageID: 1,
        data: FeedbackKeyboard.callbackData(nonce: target.nonce, action: .resultNotUseful)
      )
    case .guessableTargetID:
      return RawCallback(
        callbackID: "row-id",
        fromUserID: 42,
        chatID: 42,
        messageID: 1,
        data: FeedbackKeyboard.callbackData(nonce: "1", action: .resultUseful)
      )
    }
  }
}

private struct FeedbackCallbackEnvironment {
  let queue: DatabaseQueue
  let learning: ScheduledLearningStoreGRDB
  let state: JobLearningState
  let jobID: Int64
  let now: Date
  let handlerAudit: RecordingAuditLog
  let callbacks: RecordingTransport
  let handler: FeedbackCallbackHandler

  static func make(allowed: [Int64] = [42]) throws -> FeedbackCallbackEnvironment {
    let queue = try TestDatabase.make()
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    let jobs = ScheduledJobStoreGRDB(writer: queue, learningEnabled: true)
    let job = try jobs.create(
      NewScheduledJob(
        ownerChatID: 42,
        label: "feedback",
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
    try allowlist.seedAllowlist(userIDs: allowed)
    let access = AccessControl(allowlist: allowlist, groupChats: [])
    let handlerAudit = RecordingAuditLog()
    let processed = ProcessedUpdateStoreGRDB(writer: queue)
    let delivery = RecordingTransport()
    let handler = FeedbackCallbackHandler(
      replies: ReplySender(processed: processed, delivery: delivery, logger: TestLog.silent),
      accessControl: access,
      learning: learning,
      audit: handlerAudit,
      callbacks: delivery,
      now: {
        now
      },
      logger: TestLog.silent
    )
    return FeedbackCallbackEnvironment(
      queue: queue,
      learning: learning,
      state: state,
      jobID: job.id,
      now: now,
      handlerAudit: handlerAudit,
      callbacks: delivery,
      handler: handler
    )
  }

  func target(
    nonce: String,
    signal: OwnerSignal,
    subject: String,
    kind: FeedbackSubjectKind = .run,
    expiresAt: Date? = nil
  ) -> NewFeedbackTarget {
    NewFeedbackTarget(
      nonce: nonce,
      jobID: jobID,
      epoch: state.epoch,
      subjectKind: kind,
      subjectDigest: subject,
      allowedActions: [signal],
      ownerUserID: 42,
      chatID: 42,
      expiresAt: expiresAt ?? now.addingTimeInterval(3_600)
    )
  }

  func callback(data: String?, from: Int64 = 42, chat: Int64 = 42) -> RawCallback {
    RawCallback(
      callbackID: "feedback-callback",
      fromUserID: from,
      chatID: chat,
      messageID: 1,
      data: data
    )
  }

  func eventCount() throws -> Int {
    try count(table: "feedback_events")
  }

  func eventTransportUpdateIDs() throws -> [Int64] {
    try queue.read { db in
      try Int64.fetchAll(
        db,
        sql: "SELECT transport_update_id FROM feedback_events ORDER BY event_id"
      )
    }
  }

  func processedCount() throws -> Int {
    try count(table: "processed_updates")
  }

  func count(table: String) throws -> Int {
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
}
