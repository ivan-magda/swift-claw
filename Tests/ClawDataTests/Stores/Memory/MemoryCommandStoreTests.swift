import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct MemoryCommandStoreTests {
  private struct InjectedCrash: Error {}

  private func processedCount(_ queue: DatabaseQueue, updateID: Int64) throws -> Int {
    try queue.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM processed_updates WHERE update_id = ?",
        arguments: [updateID]
      ) ?? 0
    }
  }

  @Test
  func crashAfterClaimInForgetRollsBackClaimAndAllowsRetry() throws {
    // given - seed one item so there is a row for applyForget to delete.
    let queue = try TestDatabase.make()
    let reads = MemoryStoreGRDB(writer: queue)
    let remembered = try MemoryCommandStoreGRDB(writer: queue).applyRemember(
      updateID: 49,
      item: NewMemoryItem(text: "to be forgotten", kind: .user, sessionID: nil),
      now: Date(timeIntervalSince1970: 1)
    )
    let stored = try #require(remembered.item)
    let crashing = MemoryCommandStoreGRDB(writer: queue) {
      throw InjectedCrash()
    }
    let updateID: Int64 = 50
    let now = Date(timeIntervalSince1970: 2)

    // when — the injected crash surfaces classified at the seam, never as its raw type
    #expect(throws: StoreError.self) {
      try crashing.applyForget(updateID: updateID, itemID: stored.id, now: now)
    }

    // then - the crash fires inside the transaction: both the processed_updates claim
    // and the DELETE rolled back, so the item is still present and the claim is gone.
    #expect(try processedCount(queue, updateID: updateID) == 0)
    #expect(try reads.get(id: stored.id) != nil)

    // A retry with a non-crashing store completes successfully: claim recorded,
    // item now deleted.
    let retry = try MemoryCommandStoreGRDB(writer: queue).applyForget(
      updateID: updateID,
      itemID: stored.id,
      now: now
    )
    #expect(retry.newlyClaimed)
    #expect(try reads.get(id: stored.id) == nil)
    #expect(try processedCount(queue, updateID: updateID) == 1)
  }
}
