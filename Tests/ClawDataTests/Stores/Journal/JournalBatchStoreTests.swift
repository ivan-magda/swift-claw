import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct JournalBatchStoreTests {
  @Test
  func partialBatchKeepsFrozenDayDueAndRejectsStaleSelection() throws {
    // given
    let queue = try TestDatabase.make()
    let store = JournalStoreGRDB(writer: queue)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let sessionID = try makeSession(queue, now: now)
    let sources = try seed(
      queue,
      sessionID: sessionID,
      count: JournalLimits.batchSources,
      at: now,
      firstID: 1
    )
    _ = try store.pendingSources(ownerUserID: 42, now: now)

    // when
    let batch = try started(
      store.startBatch(
        request(Array(sources.prefix(3)), denied: false, reservedCost: 0.1),
        now: now
      )
    )
    let duplicate = try store.startBatch(
      request(Array(sources.prefix(3)), denied: false, reservedCost: 0.1),
      now: now
    )
    try store.finishBatch(
      id: batch.id,
      outcome: .written,
      usage: row(callID: batch.providerCallID, sessionID: sessionID, now: now, cost: 0.1),
      now: now
    )

    // then
    #expect(duplicate == .obsolete)
    #expect(
      try store.pendingSources(ownerUserID: 42, now: now).map(\.id)
        == Array(sources.dropFirst(3)).map(\.id)
    )
    #expect(
      try UsageStoreGRDB(writer: queue).todayTokensAndCost(
        origins: RunOrigin.proactiveOrigins,
        now: now
      ).costUSD == 0
    )
  }

  @Test
  func cancellationPreventsPublicationButStillChargesTheFinishedCallOnce() throws {
    // given
    let queue = try TestDatabase.make()
    let store = JournalStoreGRDB(writer: queue)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let sessionID = try makeSession(queue, now: now)
    let sources = try seed(
      queue,
      sessionID: sessionID,
      count: 1,
      at: now.addingTimeInterval(-86_400),
      firstID: 1
    )
    let other = try seed(queue, sessionID: sessionID, count: 1, at: now, firstID: 50)
    let batch = try started(
      store.startBatch(request(sources, denied: false, reservedCost: 0.1), now: now)
    )
    #expect(try store.canPublish(batchID: batch.id))
    #expect(try store.pendingCount(day: sources[0].day, ownerUserID: 42) == 1)

    // when
    let cancelled = try store.cancelDay(sources[0].day, ownerUserID: 42, now: now)
    let usage = row(callID: batch.providerCallID, sessionID: sessionID, now: now, cost: 0.2)
    try store.finishBatch(id: batch.id, outcome: .written, usage: usage, now: now)
    try store.finishBatch(id: batch.id, outcome: .written, usage: usage, now: now)

    // then
    #expect(cancelled == 1)
    #expect(try store.canPublish(batchID: batch.id) == false)
    #expect(try store.status(ownerUserID: 42, now: now).lastOutcome == .cancelled)
    #expect(try store.pendingCount(day: other[0].day, ownerUserID: 42) == 1)
    #expect(try usageRows(queue, callID: batch.providerCallID).count == 1)
    #expect(try UsageStoreGRDB(writer: queue).todayTokensAndCost(now: now).costUSD == 0.2)
  }

  @Test
  func bootClosesStartedWithoutReplay() throws {
    // given
    let root = try makeTemporaryRoot(prefix: "journal-boot")
    defer {
      try? FileManager.default.removeItem(at: root)
    }
    let path = root.appendingPathComponent("claw.sqlite").path
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let receipt = try abandonedBatch(path: path, now: now)

    // when
    let reopened = try ClawDatabase.makePool(path: path)
    let store = JournalStoreGRDB(writer: reopened)
    try store.reconcileAtBoot(now: now)
    try store.reconcileAtBoot(now: now)

    // then
    let reopenedPendingIDs = try store.pendingSources(ownerUserID: 42, now: now).map(\.id)
    let neverStartedIDs = receipt.pendingIDs
    #expect(reopenedPendingIDs == neverStartedIDs)
    #expect(try store.canPublish(batchID: receipt.batch.id) == false)
    let usageRowsForInterruptedCall = try usageRows(reopened, callID: receipt.batch.providerCallID)
    #expect(usageRowsForInterruptedCall.count == 1)
    #expect(usageRowsForInterruptedCall.first?["cost_usd"] == 0.1)
    #expect(try store.status(ownerUserID: 42, now: now).interruptedCount == 1)
    #expect(try store.pendingCount(day: .containing(now, timeZone: .gmt), ownerUserID: 42) == 1)
  }
}

// MARK: - Real Journal Fixtures

private extension JournalBatchStoreTests {
  func makeSession(_ writer: any DatabaseWriter, now: Date) throws -> Int64 {
    try writer.write { db in
      try db.execute(
        sql: "INSERT INTO sessions(session_key, created_ts, updated_ts) VALUES (?, ?, ?)",
        arguments: [SessionKey.telegramDM(chatID: 42), now, now]
      )
      return db.lastInsertedRowID
    }
  }

  func seed(
    _ writer: any DatabaseWriter,
    sessionID: Int64,
    count: Int,
    at activityTime: Date,
    firstID: Int
  ) throws -> [JournalSource] {
    let sources = try (firstID..<(firstID + count)).map { id in
      try JournalSource(
        id: "message:\(id)",
        scope: JournalScope(ownerUserID: 42, timeZoneID: "Europe/Istanbul"),
        sessionID: sessionID,
        occurredAt: activityTime.addingTimeInterval(Double(id - firstID) / 1000),
        day: .containing(
          activityTime,
          timeZone: try #require(TimeZone(identifier: "Europe/Istanbul"))
        ),
        ownerText: "Choose SQLite",
        assistantText: "SQLite selected",
        supportingProposal: nil,
        coderJobID: nil,
        evidence: []
      )
    }
    try writer.write { db in
      for source in sources {
        _ = try JournalStoreGRDB.insertSource(db, source: source)
      }
    }
    return sources
  }

  func row(callID: ProviderCallID, sessionID: Int64, now: Date, cost: Double) -> ProviderUsage {
    ProviderUsage(
      providerCallID: callID,
      runID: nil,
      sessionID: sessionID,
      model: "test/model",
      promptTokens: 10,
      completionTokens: 20,
      costUSD: cost,
      costSource: .heuristic,
      isEstimated: true,
      ts: now
    )
  }

  func request(
    _ sources: [JournalSource],
    denied: Bool,
    reservedCost: Double
  ) -> JournalStartRequest {
    let callID = ProviderCallID(rawValue: UUID().uuidString)
    return JournalStartRequest(
      sourceIDs: sources.map(\.id),
      scope: sources[0].scope,
      day: sources[0].day,
      sessionID: sources[0].sessionID,
      providerCallID: callID,
      estimate: .init(
        inputTokens: 10,
        totalTokens: 30,
        costUSD: denied ? 20 : 0.1,
        costSource: .heuristic
      ),
      conservativeUsage: row(
        callID: callID,
        sessionID: sources[0].sessionID,
        now: sources[0].occurredAt,
        cost: reservedCost
      ),
      budget: .default,
      costPolicy: .metered
    )
  }

  func started(_ outcome: JournalStartOutcome) throws -> JournalBatch {
    guard case .started(let batch) = outcome else {
      throw StoreError.unexpected("Expected started journal batch")
    }
    return batch
  }

  func usageRows(_ writer: any DatabaseWriter, callID: ProviderCallID) throws -> [Row] {
    try writer.read { db in
      try Row.fetchAll(
        db,
        sql: "SELECT * FROM provider_usage WHERE provider_call_id = ?",
        arguments: [callID.rawValue]
      )
    }
  }

  func abandonedBatch(path: String, now: Date) throws -> (batch: JournalBatch, pendingIDs: [String])
  {
    let pool = try ClawDatabase.makePool(path: path)
    try ClawDatabase.migrate(pool)
    let sessionID = try makeSession(pool, now: now)
    let sources = try seed(
      pool,
      sessionID: sessionID,
      count: 2,
      at: now.addingTimeInterval(-86_400),
      firstID: 1
    )
    let store = JournalStoreGRDB(writer: pool)
    let batch = try started(
      store.startBatch(request([sources[0]], denied: false, reservedCost: 0.1), now: now)
    )
    _ = try seed(pool, sessionID: sessionID, count: 1, at: now, firstID: 50)
    return (batch, [sources[1].id])
  }
}
