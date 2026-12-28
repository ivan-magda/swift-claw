import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct MemoryStoreTests {
  private func freshStore() throws -> (MemoryStoreGRDB, DatabaseQueue) {
    let queue = try TestDatabase.make()
    return (MemoryStoreGRDB(writer: queue), queue)
  }

  @Test
  func fetchRankedExcludesHighSensitivityWhenAsked() throws {
    // given - the dormant taint guard (③): a tainted turn must not auto-inject high-sensitivity.
    let (store, queue) = try freshStore()
    try insertItem(queue, text: "normal fact", importance: 2, sensitivity: "normal", at: 10)
    try insertItem(queue, text: "secret fact", importance: 2, sensitivity: "high", at: 20)

    // when
    let guarded = try store.fetchRanked(excludeSensitive: true, limit: 10)
    let unguarded = try store.fetchRanked(excludeSensitive: false, limit: 10)

    // then
    #expect(guarded.map(\.text) == ["normal fact"])
    #expect(Set(unguarded.map(\.text)) == ["normal fact", "secret fact"])
  }

  @Test
  func decodeFailsClosedOnUnrecognizedEnumValue() throws {
    // given - a corrupted sensitivity value must not silently decode to a permissive default.
    let (store, queue) = try freshStore()
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO memory_items(text, kind, sensitivity, importance, \
          source, session_id, created_at)
          VALUES ('corrupt', 'user', 'bogus', 1, 'owner', NULL, ?)
          """,
        arguments: [Date(timeIntervalSince1970: 1)]
      )
    }

    // when / then - excludeSensitive:false selects the row so decode runs and fails closed.
    #expect(throws: StoreError.self) {
      _ = try store.fetchRanked(excludeSensitive: false, limit: 10)
    }
  }

  /// Inserts a row directly so a test can set `importance`/`sensitivity` independent of the
  /// `NewMemoryItem` defaults.
  private func insertItem(
    _ queue: DatabaseQueue,
    text: String,
    importance: Int,
    sensitivity: String,
    at seconds: TimeInterval
  ) throws {
    try queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO memory_items(text, kind, sensitivity, importance, \
          source, session_id, created_at)
          VALUES (?, 'user', ?, ?, 'owner', NULL, ?)
          """,
        arguments: [text, sensitivity, importance, Date(timeIntervalSince1970: seconds)]
      )
    }
  }
}
