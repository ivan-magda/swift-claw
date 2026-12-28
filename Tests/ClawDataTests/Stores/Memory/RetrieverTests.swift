import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct RetrieverTests {
  private struct Corpus {
    let retriever: RetrieverGRDB
    let queue: DatabaseQueue
    let sessionOne: Int64
    let sessionTwo: Int64
  }

  private func makeCorpus() throws -> Corpus {
    let queue = try TestDatabase.make()
    let (sessionOne, sessionTwo) = try queue.write { db -> (Int64, Int64) in
      let one = try insertSession(db, key: "s1")
      let two = try insertSession(db, key: "s2")
      return (one, two)
    }
    return Corpus(
      retriever: RetrieverGRDB(writer: queue),
      queue: queue,
      sessionOne: sessionOne,
      sessionTwo: sessionTwo
    )
  }

  @discardableResult
  private func insertSession(_ db: Database, key: String) throws -> Int64 {
    let when = Date(timeIntervalSince1970: 1)
    try db.execute(
      sql: "INSERT INTO sessions(session_key, created_ts, updated_ts, tainted) VALUES (?, ?, ?, 0)",
      arguments: [key, when, when]
    )
    return db.lastInsertedRowID
  }

  @discardableResult
  private func insertMessage(
    _ corpus: Corpus,
    sessionID: Int64,
    content: String,
    provenance: Provenance = .trusted,
    at seconds: TimeInterval
  ) throws -> Int64 {
    try corpus.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO messages(session_id, role, content, provenance, ts)
          VALUES (?, 'user', ?, ?, ?)
          """,
        arguments: [sessionID, content, provenance.rawValue, Date(timeIntervalSince1970: seconds)]
      )
      return db.lastInsertedRowID
    }
  }

  @Test
  func untrustedRowsAreNeverRecalled() throws {
    // given — a voice transcript persisted `.untrusted` alongside an ordinary trusted row
    let corpus = try makeCorpus()
    let trustedID = try insertMessage(
      corpus,
      sessionID: corpus.sessionOne,
      content: "swift concurrency typed by the owner",
      at: 10
    )
    try insertMessage(
      corpus,
      sessionID: corpus.sessionOne,
      content: "swift concurrency spoken in a forwarded voice note",
      provenance: .untrusted,
      at: 20
    )

    // when
    let hits = try corpus.retriever.searchRelevantMessages(
      query: "swift concurrency",
      currentSessionID: corpus.sessionTwo,
      restrictToSessionID: nil,
      windowStartMessageID: nil,
      excludedMessageIDs: [],
      limit: 10
    )

    // then — resurfacing untrusted content would re-ingest it without re-arming session taint
    #expect(hits.map(\.id) == [trustedID])
  }

  @Test
  func restrictingToOneSessionDropsEveryOtherSessionsHit() throws {
    // given — the same term recorded in the searching session and in a foreign one
    let corpus = try makeCorpus()
    let ownID = try insertMessage(
      corpus,
      sessionID: corpus.sessionTwo,
      content: "swift concurrency in our own conversation",
      at: 10
    )
    let foreignID = try insertMessage(
      corpus,
      sessionID: corpus.sessionOne,
      content: "swift concurrency somewhere else entirely",
      at: 20
    )

    // when — the same query, once restricted to the searching session and once not
    let restricted = try corpus.retriever.searchRelevantMessages(
      query: "swift concurrency",
      currentSessionID: corpus.sessionTwo,
      restrictToSessionID: corpus.sessionTwo,
      windowStartMessageID: nil,
      excludedMessageIDs: [],
      limit: 10
    )
    let unrestricted = try corpus.retriever.searchRelevantMessages(
      query: "swift concurrency",
      currentSessionID: corpus.sessionTwo,
      restrictToSessionID: nil,
      windowStartMessageID: nil,
      excludedMessageIDs: [],
      limit: 10
    )

    // then — the restriction removes the foreign hit and nothing else changes
    #expect(restricted.map(\.id) == [ownID])
    #expect(Set(unrestricted.map(\.id)) == Set([ownID, foreignID]))
  }
}
