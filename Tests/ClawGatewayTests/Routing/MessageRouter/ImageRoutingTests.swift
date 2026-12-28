import ClawAgent
import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import Testing

@testable import ClawGateway

private func photoUpdate(
  id: Int64,
  from: Int64,
  caption: String? = nil,
  chat: Int64? = nil,
  chatKind: ChatKind = .private
) -> RawUpdate {
  RawUpdate(
    updateID: id,
    message: RawMessage(
      messageID: id,
      fromUserID: from,
      chatID: chat ?? from,
      text: nil,
      caption: caption,
      mediaKind: PhotoAttachment.mediaKindDescription,
      photo: PhotoAttachment(sizes: [
        PhotoSize(
          fileID: "photo-\(id)",
          fileUniqueID: "u-\(id)",
          width: 1280,
          height: 960,
          fileSizeBytes: 186_422
        ),
      ]),
      chatKind: chatKind
    ),
    editedMessage: nil
  )
}

@Suite
struct ImageRoutingTests {
  private struct Harness {
    let router: MessageRouter
    let transport: RecordingTransport
    let dispatcher: FakeTurnRunner
    let sessionMessages: SessionMessageStoreGRDB
    let pendingConfirmations: PendingConfirmationRegistry
    let cache: ImageCache
  }

  private let fetched = ImagePart(
    data: ImageFixtures.jpeg,
    mediaType: .jpeg,
    width: 1280,
    height: 960
  )

  private func makeHarness(
    allowed: [Int64],
    groupChats: Set<Int64> = [],
    imagesEnabled: Bool = true,
    fetcher: any MediaFetching = StubMediaFetcher(bytes: ImageFixtures.jpeg),
    typing: any TypingIndicator = NoopTyping()
  ) throws -> Harness {
    let queue = try TestDatabase.make()
    let allowlist = AllowlistStoreGRDB(writer: queue)
    try allowlist.seedAllowlist(userIDs: allowed)

    let transport = RecordingTransport()
    let dispatcher = FakeTurnRunner()
    let sessionMessages = SessionMessageStoreGRDB(writer: queue)
    let pendingConfirmations = PendingConfirmationRegistry()
    let cache = ImageCache()

    let service = ImageMessageService(media: fetcher, logger: TestLog.silent)
    let images: (any ImageMessageHandling)? = imagesEnabled ? service : nil

    let router = MessageRouter(
      processed: ProcessedUpdateStoreGRDB(writer: queue),
      sessionMessages: sessionMessages,
      commands: CommandStoreGRDB(writer: queue),
      memory: MemoryStoreGRDB(writer: queue),
      memoryCommands: MemoryCommandStoreGRDB(writer: queue),
      pendingConfirmations: pendingConfirmations,
      botIdentity: BotIdentity(id: 900, username: "claw_bot"),
      accessControl: AccessControl(allowlist: allowlist, groupChats: groupChats),
      delivery: transport,
      turnRunner: dispatcher,
      imageCache: cache,
      lanes: SessionLaneRegistry(),
      schedule: makeIdleScheduleSurface(writer: queue),
      images: images,
      typing: typing,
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
      cache: cache
    )
  }

  @Test
  func aCaptionIsNeverParsedAsACommand() async throws {
    // given — a caption that reads exactly like /stop
    let harness = try makeHarness(allowed: [42])

    // when
    let outcome = await harness.router.handle(
      rawUpdate: photoUpdate(id: 1, from: 42, caption: "/stop")
    )

    // then — no command ran, and the caption became an ordinary turn
    #expect(outcome == .processed)
    #expect(await harness.transport.sent.isEmpty)
    try #require(await harness.dispatcher.firstCall.waitUntilOpen())
    #expect(await harness.dispatcher.calls.count == 1)
  }

  @Test
  func aCaptionNeverResolvesAParkedConfirmation() async throws {
    // given — a parked yes/no confirmation, and a photo captioned exactly "yes"
    let harness = try makeHarness(allowed: [42])
    let sessionID = try harness.sessionMessages.loadOrCreateSession(
      sessionKey: SessionKey.telegramDM(chatID: 42),
      now: Date()
    )
    await harness.pendingConfirmations.park(.deleteItem(id: 7), sessionID: sessionID)

    // when
    let outcome = await harness.router.handle(
      rawUpdate: photoUpdate(id: 1, from: 42, caption: "yes")
    )

    // then — a caption commits nothing: the confirmation stays parked and the photo became an
    // ordinary turn
    #expect(outcome == .processed)
    #expect(await harness.pendingConfirmations.pending(sessionID: sessionID) != nil)
    #expect(await harness.transport.sent.isEmpty)
    try #require(await harness.dispatcher.firstCall.waitUntilOpen())
    #expect(await harness.dispatcher.calls.count == 1)
  }

  @Test
  func strangerPhotoGetsPrivateBotReplyAndNeverDownloads() async throws {
    // given
    let fetcher = StubMediaFetcher(bytes: ImageFixtures.jpeg)
    let harness = try makeHarness(allowed: [42], fetcher: fetcher)

    // when — a non-allowlisted sender's photo
    await harness.router.handle(rawUpdate: photoUpdate(id: 1, from: 7))

    // then — fail-closed: the private-bot line, no fetch, no turn
    let sent = await harness.transport.sent
    #expect(sent.map(\.text) == [MessageRouter.privateBotText])
    #expect(await !fetcher.didFetch)
    #expect(await harness.dispatcher.calls.isEmpty)
  }

  @Test
  func aCaptionWithoutAServiceIsStillNeverParsedAsACommand() async throws {
    // given — the opted-out path reaches dispatch, so it must clear the same bar as the enabled
    // one: a caption is untrusted content, never owner intent
    let harness = try makeHarness(allowed: [42], imagesEnabled: false)
    let sessionID = try harness.sessionMessages.loadOrCreateSession(
      sessionKey: SessionKey.telegramDM(chatID: 42),
      now: Date()
    )
    await harness.pendingConfirmations.park(.deleteItem(id: 7), sessionID: sessionID)

    // when — a caption that reads exactly like a confirmation
    let outcome = await harness.router.handle(
      rawUpdate: photoUpdate(id: 1, from: 42, caption: "yes")
    )

    // then — nothing was committed and the confirmation stays parked
    #expect(outcome == .processed)
    #expect(await harness.pendingConfirmations.pending(sessionID: sessionID) != nil)
    try #require(await harness.transport.sent.isEmpty)
    try #require(await harness.dispatcher.firstCall.waitUntilOpen())
    #expect(await harness.dispatcher.calls.count == 1)
  }

  @Test
  func onePhotoCrossesFromTheRouterThatDepositedItToTheRunnerThatReplaysIt() async throws {
    // given — a stack wired the way the composition root wires it: one cache, both ends
    let queue = try TestDatabase.make()
    let stack = try makeStack(
      writer: queue,
      outcome: .respond("a cat"),
      images: ImageMessageService(
        media: StubMediaFetcher(bytes: ImageFixtures.jpeg),
        logger: TestLog.silent
      )
    )

    // when — one photo goes in the front door and the lane runs the turn it dispatched
    let outcome = await stack.router.handle(
      rawUpdate: photoUpdate(id: 1, from: stack.chatID, caption: "Что это?")
    )
    await stack.provider.waitForRequestCount(1)

    // then — the bytes the router deposited came back out of the runner's replay, on exactly one
    // message: two ends, one cache
    #expect(outcome == .processed)
    let request = try #require(await stack.provider.requests.first)
    let carrying = request.filter { message in
      message.content.images.isEmpty == false
    }
    #expect(carrying.count == 1)
    #expect(carrying.first?.content.images == [fetched])
  }

  @Test
  func shutdownCancellationLeavesThePhotoUpdateUnclaimedForRedelivery() async throws {
    // given — a download parked mid-flight when graceful shutdown cancels the intake task
    let downloading = AsyncGate()
    let fetcher = StubMediaFetcher(bytes: ImageFixtures.jpeg, parkFirst: downloading)
    let harness = try makeHarness(allowed: [42], fetcher: fetcher)
    let update = photoUpdate(id: 1, from: 42)

    // when — the poller task is cancelled while the photo is still being downloaded
    let intake = Task {
      await harness.router.handle(rawUpdate: update)
    }
    let started = await downloading.waitUntilOpen()
    intake.cancel()
    let outcome = await intake.value
    try #require(started)

    // then — a no-claim retry: nothing sent, no turn, the update left for the re-poll …
    #expect(outcome == .transientFailure)
    #expect(await harness.transport.sent.isEmpty)
    #expect(await harness.dispatcher.calls.isEmpty)

    let redelivered = await harness.router.handle(rawUpdate: update)
    try #require(redelivered == .processed)
    try #require(await harness.dispatcher.firstCall.waitUntilOpen())
    let call = try #require(await harness.dispatcher.calls.first)
    #expect(await harness.cache.images(sessionID: call.sessionID).isEmpty == false)
  }
}
