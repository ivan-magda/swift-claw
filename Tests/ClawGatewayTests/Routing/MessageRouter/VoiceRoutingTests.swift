import ClawAgent
import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import Testing

@testable import ClawGateway

private func voiceUpdate(
  id: Int64,
  from: Int64,
  durationSeconds: Int = 8,
  chat: Int64? = nil,
  chatKind: ChatKind = .private,
  replyToUserID: Int64? = nil
) -> RawUpdate {
  RawUpdate(
    updateID: id,
    message: RawMessage(
      messageID: id,
      fromUserID: from,
      chatID: chat ?? from,
      text: nil,
      caption: nil,
      mediaKind: VoiceAttachment.mediaKindDescription,
      voice: VoiceAttachment(
        fileID: "voice-\(id)",
        durationSeconds: durationSeconds,
        mimeType: "audio/ogg",
        fileSizeBytes: 4
      ),
      chatKind: chatKind,
      replyToMessageID: replyToUserID == nil ? nil : 5,
      replyToUserID: replyToUserID
    ),
    editedMessage: nil
  )
}

@Suite
struct VoiceRoutingTests {
  private struct Harness {
    let router: MessageRouter
    let transport: RecordingTransport
    let dispatcher: FakeTurnRunner
    let sessionMessages: SessionMessageStoreGRDB
    let pendingConfirmations: PendingConfirmationRegistry
    let fetcher: StubMediaFetcher
    let staging: URL
  }

  private func makeHarness(
    allowed: [Int64],
    transcriber: any VoiceTranscribing = StubVoiceTranscriber()
  ) throws -> Harness {
    let queue = try TestDatabase.make()
    let allowlist = AllowlistStoreGRDB(writer: queue)
    try allowlist.seedAllowlist(userIDs: allowed)

    let transport = RecordingTransport()
    let dispatcher = FakeTurnRunner()
    let sessionMessages = SessionMessageStoreGRDB(writer: queue)
    let pendingConfirmations = PendingConfirmationRegistry()
    let staging = try makeTemporaryRoot(prefix: "voice-routing-tests")

    let fetcher = StubMediaFetcher()
    let voice = VoiceMessageService(
      fetcher: fetcher,
      transcriber: transcriber,
      stagingDirectory: staging,
      redactor: SecretRedactor(secretValues: []),
      logger: TestLog.silent
    )

    let router = MessageRouter(
      processed: ProcessedUpdateStoreGRDB(writer: queue),
      sessionMessages: sessionMessages,
      commands: CommandStoreGRDB(writer: queue),
      memory: MemoryStoreGRDB(writer: queue),
      memoryCommands: MemoryCommandStoreGRDB(writer: queue),
      pendingConfirmations: pendingConfirmations,
      botIdentity: BotIdentity(id: 900, username: "claw_bot"),
      accessControl: AccessControl(allowlist: allowlist, groupChats: []),
      delivery: transport,
      turnRunner: dispatcher,
      imageCache: ImageCache(),
      lanes: SessionLaneRegistry(),
      schedule: makeIdleScheduleSurface(writer: queue),
      voice: voice,
      coordinator: ApprovalCoordinator(),
      journalCapture: nil,
      notifyJournal: {},
      journal: nil,
      doctor: StubDoctorReporter(),
      logger: TestLog.silent
    )

    return Harness(
      router: router,
      transport: transport,
      dispatcher: dispatcher,
      sessionMessages: sessionMessages,
      pendingConfirmations: pendingConfirmations,
      fetcher: fetcher,
      staging: staging
    )
  }

  @Test
  func ownerVoiceDispatchesAnUntrustedTurnAndTaintsTheSession() async throws {
    // given
    let harness = try makeHarness(allowed: [42])
    defer { try? FileManager.default.removeItem(at: harness.staging) }

    // when
    let outcome = await harness.router.handle(rawUpdate: voiceUpdate(id: 1, from: 42))
    try #require(await harness.dispatcher.firstCall.waitUntilOpen())

    // then — the transcript became the turn's text, persisted untrusted, and the session tainted
    #expect(outcome == .processed)
    #expect(await harness.transport.sent.isEmpty)
    let call = try #require(await harness.dispatcher.calls.first)
    let snapshot = try harness.sessionMessages.loadContextSnapshot(
      sessionID: call.sessionID,
      throughMessageID: call.triggerMessageID,
      limit: 10
    )
    #expect(
      snapshot.history == [
        StoredMessage(role: .user, content: "spoken words", provenance: .untrusted),
      ]
    )
    #expect(snapshot.isTainted)
  }

  @Test
  func spokenCommandIsNeverParsedAsACommand() async throws {
    // given — a transcript that reads exactly like /stop
    let harness = try makeHarness(
      allowed: [42],
      transcriber: StubVoiceTranscriber(transcript: "/stop")
    )
    defer { try? FileManager.default.removeItem(at: harness.staging) }

    // when
    let outcome = await harness.router.handle(rawUpdate: voiceUpdate(id: 1, from: 42))
    try #require(await harness.dispatcher.firstCall.waitUntilOpen())

    // then — it dispatched an ordinary turn; no command reply was sent
    #expect(outcome == .processed)
    #expect(await harness.dispatcher.calls.count == 1)
    #expect(await harness.transport.sent.isEmpty)
  }

  @Test
  func voiceTranscriptNeverResolvesAParkedConfirmation() async throws {
    // given — a parked yes/no confirmation, and a voice note whose transcript is exactly "yes"
    let harness = try makeHarness(
      allowed: [42],
      transcriber: StubVoiceTranscriber(transcript: "yes")
    )
    defer { try? FileManager.default.removeItem(at: harness.staging) }
    let sessionID = try harness.sessionMessages.loadOrCreateSession(
      sessionKey: SessionKey.telegramDM(chatID: 42),
      now: Date()
    )
    await harness.pendingConfirmations.park(.deleteItem(id: 7), sessionID: sessionID)

    // when
    let outcome = await harness.router.handle(rawUpdate: voiceUpdate(id: 1, from: 42))
    try #require(await harness.dispatcher.firstCall.waitUntilOpen())

    // then — machine-derived "yes" commits nothing: the confirmation stays parked and the
    // transcript became an ordinary untrusted turn
    #expect(outcome == .processed)
    #expect(await harness.pendingConfirmations.pending(sessionID: sessionID) != nil)
    #expect(await harness.dispatcher.calls.count == 1)
    #expect(await harness.transport.sent.isEmpty)
  }

  @Test
  func strangerVoiceGetsPrivateBotReplyAndNeverDownloads() async throws {
    // given
    let harness = try makeHarness(allowed: [42])
    defer { try? FileManager.default.removeItem(at: harness.staging) }

    // when — a non-allowlisted sender's voice note
    await harness.router.handle(rawUpdate: voiceUpdate(id: 1, from: 7))

    // then — fail-closed: the private-bot line, no fetch, no turn
    let sent = await harness.transport.sent
    #expect(sent.map(\.text) == [MessageRouter.privateBotText])
    #expect(await !harness.fetcher.didFetch)
    #expect(await harness.dispatcher.calls.isEmpty)
  }

  @Test
  func shutdownCancellationLeavesTheVoiceUpdateUnclaimedForRedelivery() async throws {
    // given — an engine parked mid-transcription when graceful shutdown cancels the intake task
    let transcribing = AsyncGate()
    let harness = try makeHarness(
      allowed: [42],
      transcriber: StubVoiceTranscriber(parkFirst: transcribing)
    )
    defer { try? FileManager.default.removeItem(at: harness.staging) }
    let update = voiceUpdate(id: 1, from: 42)

    // when — the poller task is cancelled while the voice note is still being handled
    let intake = Task {
      await harness.router.handle(rawUpdate: update)
    }
    let started = await transcribing.waitUntilOpen()
    intake.cancel()
    let outcome = await intake.value
    try #require(started)

    // then — a no-claim retry: nothing sent, no turn, the update left for the re-poll …
    #expect(outcome == .transientFailure)
    #expect(await harness.transport.sent.isEmpty)
    #expect(await harness.dispatcher.calls.isEmpty)

    // … so the post-restart redelivery produces the turn the first delivery never did
    let redelivered = await harness.router.handle(rawUpdate: update)
    try #require(redelivered == .processed)
    try #require(await harness.dispatcher.firstCall.waitUntilOpen())
    let call = try #require(await harness.dispatcher.calls.first)
    let snapshot = try harness.sessionMessages.loadContextSnapshot(
      sessionID: call.sessionID,
      throughMessageID: call.triggerMessageID,
      limit: 10
    )
    #expect(snapshot.history.map(\.content) == ["spoken words"])
  }
}
