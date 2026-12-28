import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct DiskFullMappingTests {
  @Test
  func coderWriterMapsDiskFull() throws {
    // given
    let fixture = try CoderStoreFixture()
    let id = try fixture.admittedID()
    let result = CoderResult(
      state: .succeeded,
      summary: String(repeating: "x", count: 1_000_000),
      workspacePath: nil,
      startingCommit: nil,
      baselineObserved: false,
      changedFiles: nil,
      branch: nil,
      commit: nil,
      publication: .absent,
      reportedChecks: [],
      reportedUsage: nil,
      commitAuthor: nil,
      githubActor: nil,
      failure: nil
    )
    try fixture.queue.writeWithoutTransaction { db in
      let pages = try #require(try Int.fetchOne(db, sql: "PRAGMA page_count"))
      try db.execute(sql: "PRAGMA max_page_count = \(pages)")
    }
    // when
    #expect(throws: StoreError.diskFull) {
      try fixture.store.complete(
        id: id,
        expectedState: .admitted,
        result: result,
        chunks: [],
        releaseReservation: true,
        journalCapture: nil,
        now: fixture.now
      )
    }
    // then
    #expect(try fixture.store.job(id: id)?.state == .admitted)
  }
}
