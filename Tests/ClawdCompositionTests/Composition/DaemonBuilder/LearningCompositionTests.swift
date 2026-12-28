import ClawCore
import ClawData
import ClawGateway
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import clawd

/// The composition root is the only production writer of three of the five frozen compatibility
/// fields, and the only place the learning flag decides whether the loop exists at all. The
/// `TurnRunner` hop is tested against a double, so without this suite the real closure never runs.
@Suite
struct LearningCompositionTests {
  @Test
  func freeTextChallengeOpeningAndInterceptionShareTheLearningFeatureGate() async throws {
    // given — both roots hold the same kind of payload-bearing target
    for learningEnabled in [true, false] {
      let builder = try LearningComposition.makeBuilder(learningEnabled: learningEnabled)
      try builder.stores.allowlist.seedAllowlist(userIDs: [777])
      let now = Date(timeIntervalSince1970: 1_782_000_600)
      let job = try LearningComposition.createJob(builder, now: now)
      let state = try LearningComposition.fixtures(builder).seedArmedJob(jobID: job.id, now: now)
      let target = NewFeedbackTarget(
        nonce: "composition-challenge-\(learningEnabled)",
        jobID: job.id,
        epoch: state.epoch,
        subjectKind: .run,
        subjectDigest: "41",
        allowedActions: [.resultCorrection],
        ownerUserID: 777,
        chatID: 777,
        expiresAt: .distantFuture
      )
      try LearningComposition.fixtures(builder).seedTargets([target])
      if !learningEnabled {
        let residual = NewFeedbackTarget(
          nonce: "residual-disabled-challenge",
          jobID: job.id,
          epoch: state.epoch,
          subjectKind: .run,
          subjectDigest: "43",
          allowedActions: [.resultCorrection],
          ownerUserID: 777,
          chatID: 777,
          expiresAt: .distantFuture
        )
        try LearningComposition.fixtures(builder).seedTargets([residual])
        let tap = FeedbackTap(
          nonce: residual.nonce,
          signal: .resultCorrection,
          ownerUserID: 777,
          chatID: 777,
          transportUpdateID: 89
        )
        let opened = try builder.stores.learning.consumeAndOpenChallenge(
          tap,
          prompt: LearningComposition.challengePrompt(for: tap),
          now: now
        )
        guard case .challengeOpened = opened else {
          Issue.record("failed to seed the residual challenge")
          return
        }
      }
      let coordination = DaemonBuilder.TurnCoordination()
      let router = builder.makeIntakeRouter(
        coordination: coordination,
        turnRunner: IdleCompositionTurns(),
        imageCache: ImageCache(),
        scheduleSurface: LearningComposition.scheduleSurface(builder),
        approvalCallbacks: nil,
        doctor: IdleCompositionDoctor(),
        learning: nil,
        presentations: nil,
        journal: nil
      )

      // when — correction tap, then its free-text payload
      let callbackOutcome = await router.handle(
        rawUpdate: RawUpdate(
          updateID: learningEnabled ? 90 : 91,
          message: nil,
          editedMessage: nil,
          callback: RawCallback(
            callbackID: "composition-challenge",
            fromUserID: 777,
            chatID: 777,
            messageID: 1,
            data: FeedbackKeyboard.callbackData(nonce: target.nonce, action: .resultCorrection)
          )
        )
      )
      let opened = try builder.stores.learning.liveChallenge(ownerUserID: 777, chatID: 777)
      #expect(opened?.subjectDigest == (learningEnabled ? "41" : "43"))
      let ownerText = "The result omitted the price change."
      let messageOutcome = await router.handle(
        rawUpdate: RawUpdate(
          updateID: learningEnabled ? 92 : 93,
          message: RawMessage(
            messageID: 2,
            fromUserID: 777,
            chatID: 777,
            text: ownerText,
            caption: nil,
            mediaKind: nil,
            chatKind: .private,
            chatTitle: nil,
            messageThreadID: nil,
            senderDisplayName: nil
          ),
          editedMessage: nil
        )
      )
      let remaining = try builder.stores.learning.liveChallenge(ownerUserID: 777, chatID: 777)
      let sessionID = try builder.stores.sessionMessages.findSession(
        sessionKey: SessionKey.telegramDM(chatID: 777)
      )
      var ordinaryHistory: [StoredMessage] = []
      if let sessionID {
        ordinaryHistory = try builder.stores.sessionMessages.loadContextSnapshot(
          sessionID: sessionID,
          throughMessageID: .max,
          limit: 10
        ).history
      }
      let runHealth = try builder.stores.runs.runsHealth(now: now)

      // then — disabling learning wires neither half and leaves the target untouched
      let stored = try #require(try builder.stores.learning.feedbackTarget(nonce: target.nonce))
      #expect(callbackOutcome == (learningEnabled ? .processed : .skipped))
      #expect((stored.consumedAt != nil) == learningEnabled)
      #expect(messageOutcome == .processed)
      #expect((remaining == nil) == learningEnabled)
      #expect(ordinaryHistory.map(\.content) == (learningEnabled ? [] : [ownerText]))
      #expect(runHealth.inFlight == (learningEnabled ? 0 : 1))
    }
  }
}

// MARK: - Fixtures

private enum LearningComposition {
  static func makeBuilder(
    learningEnabled: Bool,
    http: ScriptedHTTPExecutor = ScriptedHTTPExecutor([])
  ) throws -> DaemonBuilder {
    var environment = [
      AppConfig.EnvKey.stateRoot: NSTemporaryDirectory() + "clawd-learn-" + UUID().uuidString,
      AppConfig.EnvKey.llmModel: CompositionAcceptance.qualifiedModel,
    ]
    if learningEnabled {
      environment[AppConfig.EnvKey.learningEnabled] = "true"
    }
    return try CompositionAcceptance.makeBuilder(
      http: http,
      config: try AppConfig.load(environment: environment)
    )
  }

  static func fixtures(_ builder: DaemonBuilder) throws -> TestLearningFixtures {
    let queue = try DatabaseQueue(path: EnvironmentLoader.databasePath(config: builder.config))
    return TestLearningFixtures(writer: queue)
  }

  static func createJob(
    _ builder: DaemonBuilder,
    now: Date,
    label: String = "digest"
  ) throws -> ScheduledJob {
    try builder.stores.scheduledJobs.create(
      NewScheduledJob(
        ownerChatID: 777,
        label: label,
        prompt: "Summarize my unread items",
        recurrence: nil,
        timezone: "Europe/Berlin",
        nextOccurrence: now
      ),
      now: now
    )
  }

  static func scheduleSurface(_ builder: DaemonBuilder) -> ScheduleSurface {
    ScheduleSurface(
      parser: IdleCompositionScheduleParser(),
      validator: ScheduleDraftValidator(minIntervalMinutes: 5, defaultTimezone: .gmt),
      calculator: OccurrenceCalculator(),
      jobs: builder.stores.scheduledJobs,
      commands: builder.stores.scheduleCommands
    )
  }

  static func challengePrompt(for tap: FeedbackTap) -> [LearningNoticeChunk] {
    let payload = "Reply with what this result should have done differently."
    return [
      LearningNoticeChunk(
        subjectDigest: FeedbackChallengeDeliveryIdentity.digest(targetNonce: tap.nonce),
        ordinal: 0,
        chatID: tap.chatID,
        payload: payload,
        payloadHash: ContentHash.fnv1a(payload)
      ),
    ]
  }
}

private actor IdleCompositionTurns: TurnDispatching {
  func run(runID: Int64, sessionID: Int64, chatID: Int64, triggerMessageID: Int64) async throws {}
}

private struct IdleCompositionScheduleParser: ScheduleDraftParsing {
  func parse(ownerText: String, sessionID: Int64) async -> ScheduleDraftParseResult {
    .unparseable
  }
}
