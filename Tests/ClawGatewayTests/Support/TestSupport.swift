import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

actor FakeTurnRunner: TurnDispatching {
  struct Call: Sendable, Equatable {
    let runID: Int64
    let sessionID: Int64
    let chatID: Int64
    let triggerMessageID: Int64
  }

  private(set) var calls: [Call] = []
  nonisolated let firstCall = AsyncGate()

  func run(runID: Int64, sessionID: Int64, chatID: Int64, triggerMessageID: Int64) async throws {
    calls.append(
      Call(runID: runID, sessionID: sessionID, chatID: chatID, triggerMessageID: triggerMessageID)
    )
    firstCall.open()
  }
}

/// The first batch is followed by an idle long poll until the service is cancelled.
actor RecordingTransport: TelegramTransport {
  struct DraftRecord: Sendable, Equatable {
    let chatID: Int64
    let draftID: Int64
    let markdown: String
  }

  struct CallbackAnswer: Sendable, Equatable {
    let id: String
    let text: String?
  }

  struct MarkupEdit: Sendable, Equatable {
    let chatID: Int64
    let messageID: Int64
    let replyMarkup: String?
  }

  private(set) var sent: [(target: DeliveryTarget, text: String)] = []
  private(set) var answeredCallbacks: [CallbackAnswer] = []
  private(set) var markupEdits: [MarkupEdit] = []
  private(set) var richSends: [(target: DeliveryTarget, markdown: String)] = []
  private(set) var drafts: [DraftRecord] = []
  private(set) var sendAttempts = 0
  nonisolated let firstSend = AsyncGate()
  nonisolated let firstDraft = AsyncGate()
  nonisolated let nextPoll = AsyncGate()
  private(set) var lastAllowedUpdates: [String] = []
  private(set) var lastOffset: Int64?

  private let onSend: @Sendable (String) -> Void
  private let markupEditGate: AsyncGate?
  private var batches: [[RawUpdate]]
  private let sendError: TelegramError?
  /// Fails the rich send whose `sendAttempts` index equals this, and poisons that row's plain
  /// fallback too — so the whole delivery fails, modeling a genuinely undeliverable row mid-batch.
  private let failSendAtAttempt: Int?

  private var failPlainFallbackNext = false

  init(
    batches: [[RawUpdate]] = [],
    sendError: TelegramError? = nil,
    failSendAtAttempt: Int? = nil,
    markupEditGate: AsyncGate? = nil,
    onSend: @escaping @Sendable (String) -> Void = { _ in }
  ) {
    self.onSend = onSend
    self.markupEditGate = markupEditGate
    self.batches = batches
    self.sendError = sendError
    self.failSendAtAttempt = failSendAtAttempt
  }

  func getMe() async throws -> BotIdentity {
    BotIdentity(id: 1, username: "claw_bot")
  }

  func getUpdates(
    offset: Int64?,
    timeout: Int,
    allowedUpdates: [String]
  ) async throws -> [RawUpdate] {
    lastAllowedUpdates = allowedUpdates
    lastOffset = offset
    if batches.isEmpty {
      nextPoll.open()
      await suspendUntilCancelled()
      return []
    }
    return batches.removeFirst()
  }

  // Recorded sends don't render keyboards; prompt-row assertions are DB-side (outbox rows).
  func sendMessage(
    to target: DeliveryTarget,
    text: String,
    replyMarkup: String?
  ) async throws -> Int64 {
    sendAttempts += 1
    if let sendError {
      throw sendError  // simulate a transient send failure (direct canned reply, or rich fallback)
    }
    if failPlainFallbackNext {
      failPlainFallbackNext = false
      throw TelegramError.transport("plain fallback down")  // this row is undeliverable mid-batch
    }
    onSend(text)
    sent.append((target, text))
    firstSend.open()
    return Int64(sendAttempts)
  }

  func sendRichMessage(
    to target: DeliveryTarget,
    markdown: String,
    replyMarkup: String?
  ) async throws -> Int64 {
    sendAttempts += 1
    if sendAttempts == failSendAtAttempt {
      failPlainFallbackNext = true  // the dispatcher's plain retry for THIS row must also fail
      throw TelegramError.transport("rich down")
    }
    richSends.append((target, markdown))
    firstSend.open()
    return Int64(sendAttempts)
  }

  func sendRichMessageDraft(
    chatID: Int64,
    draftID: Int64,
    markdown: String,
    stopControl: DraftStopControl
  ) async throws -> Bool {
    drafts.append(DraftRecord(chatID: chatID, draftID: draftID, markdown: markdown))
    firstDraft.open()
    return true
  }

  func sendChatAction(chatID: Int64, messageThreadID: Int64?, action: String) async throws {}

  func answerCallbackQuery(id: String, text: String?) async throws {
    answeredCallbacks.append(CallbackAnswer(id: id, text: text))
  }

  func editMessageReplyMarkup(chatID: Int64, messageID: Int64, replyMarkup: String?) async throws {
    await markupEditGate?.wait()
    try Task.checkCancellation()
    markupEdits.append(MarkupEdit(chatID: chatID, messageID: messageID, replyMarkup: replyMarkup))
  }

}

func draftStopUpdate(id: Int64, chat: Int64, draftID: Int64) -> RawUpdate {
  RawUpdate(
    updateID: id,
    message: nil,
    editedMessage: nil,
    draftStop: RawDraftStop(
      chatID: chat,
      chatKind: .private,
      messageThreadID: nil,
      draftID: draftID
    )
  )
}

func textUpdate(
  id: Int64,
  from: Int64,
  chat: Int64? = nil,
  text: String,
  chatKind: ChatKind = .private,
  chatTitle: String? = nil,
  messageThreadID: Int64? = nil,
  senderDisplayName: String? = nil,
  isForwarded: Bool = false
) -> RawUpdate {
  RawUpdate(
    updateID: id,
    message: RawMessage(
      messageID: id,
      fromUserID: from,
      chatID: chat ?? from,
      text: text,
      caption: nil,
      mediaKind: nil,
      chatKind: chatKind,
      chatTitle: chatTitle,
      messageThreadID: messageThreadID,
      senderDisplayName: senderDisplayName,
      isForwarded: isForwarded
    ),
    editedMessage: nil
  )
}

/// A seeded in-memory database: a session, an inbound message, and a RUNNING run with no outbox row.
/// The RUNNING-with-no-outbox shape also represents a crash midway through a turn.
struct SeededFixture {
  let writer: any DatabaseWriter
  let outbox: OutboxStoreGRDB
  let runs: RunStoreGRDB
  let runID: Int64
  let chatID: Int64
}

/// Seeds a RUNNING turn for reply commits or boot reconciliation.
func makeSeededFixture(
  chatID: Int64 = 42,
  sessionKey: String? = nil,
  telegramMessageID: Int64? = nil
) throws -> SeededFixture {
  let queue = try TestDatabase.make()

  let runID = try seedRun(
    in: queue,
    chatID: chatID,
    sessionKey: sessionKey,
    telegramMessageID: telegramMessageID
  )
  return SeededFixture(
    writer: queue,
    outbox: OutboxStoreGRDB(writer: queue),
    runs: RunStoreGRDB(writer: queue),
    runID: runID,
    chatID: chatID
  )
}

/// Seeds one more session + inbound message + RUNNING run into an already-migrated database, so a
/// fixture can hold the runs of several chats — the shape a drain across chats needs.
@discardableResult
func seedRun(
  in writer: any DatabaseWriter,
  chatID: Int64,
  updateID: Int64 = 1,
  sessionKey: String? = nil,
  telegramMessageID: Int64? = nil
) throws -> Int64 {
  let claim = try SessionMessageStoreGRDB(writer: writer).claimAndPersistInbound(
    InboundMessage(
      updateID: updateID,
      sessionKey: sessionKey ?? SessionKey.telegramDM(chatID: chatID),
      chatID: chatID,
      userID: chatID,
      text: "hi",
      isEdited: false,
      telegramMessageID: telegramMessageID,
      journalAdmission: nil,
      ts: Date()
    )
  )
  let runID = try #require(claim.runID)
  _ = try #require(try RunStoreGRDB(writer: writer).pickUp(runID: runID, now: Date()))
  return runID
}

/// Scripted draft parser: returns results in order (last one sticks), records every owner text.
actor FakeDraftParser: ScheduleDraftParsing {
  private var results: [ScheduleDraftParseResult]
  private(set) var ownerTexts: [String] = []

  init(results: [ScheduleDraftParseResult]) {
    self.results = results
  }

  init(result: ScheduleDraftParseResult) {
    self.init(results: [result])
  }

  func parse(ownerText: String, sessionID: Int64) async -> ScheduleDraftParseResult {
    ownerTexts.append(ownerText)
    guard results.isEmpty == false else {
      return .unparseable
    }
    return results.count == 1 ? results[0] : results.removeFirst()
  }
}

/// An inert schedule surface for router tests that never touch `/schedule` — real stores over
/// the harness's own writer, a parser that can only fail.
func makeIdleScheduleSurface(writer: any DatabaseWriter) -> ScheduleSurface {
  ScheduleSurface(
    parser: FakeDraftParser(result: .unparseable),
    validator: ScheduleDraftValidator(minIntervalMinutes: 5, defaultTimezone: .gmt),
    calculator: OccurrenceCalculator(),
    jobs: ScheduledJobStoreGRDB(writer: writer),
    commands: ScheduleCommandStoreGRDB(writer: writer)
  )
}
