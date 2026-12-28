import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct SessionMessageStoreTests {
  private func freshStore() throws -> SessionMessageStoreGRDB {
    let queue = try TestDatabase.make()
    return SessionMessageStoreGRDB(writer: queue)
  }

  private func inbound(
    updateID: Int64,
    chatID: Int64 = 42,
    text: String,
    provenance: Provenance = .trusted
  ) -> InboundMessage {
    InboundMessage(
      updateID: updateID,
      sessionKey: SessionKey.telegramDM(chatID: chatID),
      chatID: chatID,
      userID: chatID,
      text: text,
      isEdited: false,
      provenance: provenance,
      journalAdmission: nil,
      ts: Date()
    )
  }

  @Test
  func duplicateUpdateIsNotReclaimedAndPersistsNothingNew() throws {
    // given
    let store = try freshStore()
    _ = try store.claimAndPersistInbound(inbound(updateID: 1, text: "first"))

    // when — same update_id redelivered
    let again = try store.claimAndPersistInbound(inbound(updateID: 1, text: "first"))

    // then — claim fails, no second message
    #expect(again.newlyClaimed == false)
    #expect(again.sessionID == nil)
  }

  @Test
  func claimAndPersistRollsBackEntirelyWhenTheRunInsertAborts() throws {
    // given
    let queue = try TestDatabase.make()
    try queue.write { db in
      try db.execute(
        sql: "CREATE TRIGGER boom BEFORE INSERT ON runs BEGIN SELECT RAISE(ABORT, 'boom'); END"
      )
    }
    let store = SessionMessageStoreGRDB(writer: queue)

    // when / then
    #expect(throws: (any Error).self) {
      try store.claimAndPersistInbound(inbound(updateID: 1, text: "hi"))
    }
    let counts = try queue.read { db in
      (
        claims: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM processed_updates") ?? -1,
        sessions: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sessions") ?? -1,
        messages: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages") ?? -1,
        runs: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM runs") ?? -1
      )
    }
    #expect(counts.claims == 0)
    #expect(counts.sessions == 0)
    #expect(counts.messages == 0)
    #expect(counts.runs == 0)
  }

  @Test
  func corruptProvenanceFailsClosedInsteadOfDecodingTrusted() throws {
    // given — a persisted message whose provenance left the vocabulary (rollback / hand-edit)
    let queue = try TestDatabase.make()
    let store = SessionMessageStoreGRDB(writer: queue)
    let claim = try store.claimAndPersistInbound(inbound(updateID: 1, text: "hello"))
    let sessionID = try #require(claim.sessionID)
    let messageID = try #require(claim.messageID)
    try queue.write { db in
      try db.execute(
        sql: "UPDATE messages SET provenance = 'quarantined' WHERE id = ?",
        arguments: [messageID]
      )
    }

    // when / then — the load throws; it must never render the row as trusted (§12)
    #expect(throws: StoreError.self) {
      _ = try store.loadContextSnapshot(
        sessionID: sessionID,
        throughMessageID: messageID,
        limit: 10
      )
    }
  }

  @Test
  func corruptRoleFailsClosedInsteadOfDecodingUser() throws {
    // given
    let queue = try TestDatabase.make()
    let store = SessionMessageStoreGRDB(writer: queue)
    let claim = try store.claimAndPersistInbound(inbound(updateID: 1, text: "hello"))
    let sessionID = try #require(claim.sessionID)
    let messageID = try #require(claim.messageID)
    try queue.write { db in
      try db.execute(
        sql: "UPDATE messages SET role = 'oracle' WHERE id = ?",
        arguments: [messageID]
      )
    }

    // when / then
    #expect(throws: StoreError.self) {
      _ = try store.loadContextSnapshot(
        sessionID: sessionID,
        throughMessageID: messageID,
        limit: 10
      )
    }
  }
}

// MARK: - Provider Replay State

/// One way a `messages` row can hold replay state the loader must refuse, and whether producing it
/// at all needs the v9 pair CHECK suspended.
private struct StateCorruption: Sendable, CustomTestStringConvertible {
  let label: String
  let issuer: DatabaseValue
  let payload: DatabaseValue
  let violatesPairCheck: Bool

  var testDescription: String {
    label
  }
}

extension SessionMessageStoreTests {
  /// Deliberately not valid UTF-8: a seam that decoded the blob as text on its way through would
  /// mangle these bytes instead of round-tripping them, and a payload that happened to be a legible
  /// string would hide that.
  static let binaryPayload = Data([0x00, 0xC3, 0x28, 0xFF, 0xFE, 0x01, 0x80])
  static let issuerText = "openai-chatgpt-responses-v1:aaaa:bbbb:cccc"

  fileprivate static let corruptions: [StateCorruption] = [
    StateCorruption(
      label: "issuer without payload",
      issuer: issuerText.databaseValue,
      payload: .null,
      violatesPairCheck: true
    ),
    StateCorruption(
      label: "payload without issuer",
      issuer: .null,
      payload: binaryPayload.databaseValue,
      violatesPairCheck: true
    ),
    StateCorruption(
      label: "payload stored as text",
      issuer: issuerText.databaseValue,
      payload: "not a blob".databaseValue,
      violatesPairCheck: false
    ),
    StateCorruption(
      label: "payload stored as an integer",
      issuer: issuerText.databaseValue,
      payload: (7 as Int64).databaseValue,
      violatesPairCheck: false
    ),
    StateCorruption(
      label: "issuer stored as a blob",
      issuer: Data([0x01, 0x02]).databaseValue,
      payload: binaryPayload.databaseValue,
      violatesPairCheck: false
    ),
    StateCorruption(
      label: "payload over the per-message cap",
      issuer: issuerText.databaseValue,
      payload: Data(repeating: 0xAB, count: (1 << 20) + 1).databaseValue,
      violatesPairCheck: false
    ),
  ]
}

extension SessionMessageStoreTests {
  private struct StateFixture {
    let queue: DatabaseQueue
    let store: SessionMessageStoreGRDB
    let sessionID: Int64
  }

  private func stateFixture() throws -> StateFixture {
    let queue = try TestDatabase.make()
    let store = SessionMessageStoreGRDB(writer: queue)
    let claim = try store.claimAndPersistInbound(inbound(updateID: 1, text: "summarise it"))
    let sessionID = try #require(claim.sessionID)
    _ = try #require(claim.messageID)
    return StateFixture(
      queue: queue,
      store: store,
      sessionID: sessionID
    )
  }

  /// Writes an assistant anchor with its state columns bound to raw storage values, so a fixture can
  /// place bytes the store's own insert path would never produce.
  private func insertAnchor(
    _ fixture: StateFixture,
    issuer: DatabaseValue,
    payload: DatabaseValue,
    suspendPairCheck: Bool = false
  ) throws -> Int64 {
    try fixture.queue.write { db in
      if suspendPairCheck {
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
      }
      defer { try? db.execute(sql: "PRAGMA ignore_check_constraints = OFF") }

      try db.execute(
        sql: """
          INSERT INTO messages(session_id, role, content, provenance, ts, tool_calls,
            provider_state_issuer, provider_state)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          fixture.sessionID,
          MessageRole.assistant.rawValue,
          "on it",
          Provenance.trusted.rawValue,
          Date(),
          #"[{"id":"c1","name":"web_fetch","arguments":"{}"}]"#,
          issuer,
          payload,
        ]
      )
      return db.lastInsertedRowID
    }
  }

  private func loadHistory(_ fixture: StateFixture) throws -> [StoredMessage] {
    try fixture.store.loadContextSnapshot(
      sessionID: fixture.sessionID,
      throughMessageID: Int64.max,
      limit: 50
    ).history
  }

  @Test(arguments: SessionMessageStoreTests.corruptions)
  fileprivate func invalidProviderStateIsDroppedAndTheMessageSurvives(
    _ corruption: StateCorruption
  ) throws {
    // given
    let fixture = try stateFixture()
    _ = try insertAnchor(
      fixture,
      issuer: corruption.issuer,
      payload: corruption.payload,
      suspendPairCheck: corruption.violatesPairCheck
    )

    // when
    let history = try loadHistory(fixture)

    // then — only the optional state is refused; the ordinary message stays whole and usable
    #expect(history.count == 2)
    let anchor = try #require(history.last)
    #expect(anchor.providerState == nil)
    #expect(anchor.role == .assistant)
    #expect(anchor.content == "on it")
    #expect(anchor.provenance == .trusted)
    #expect(anchor.toolCallsJSON?.contains("web_fetch") == true)
    #expect(history.first?.content == "summarise it")
  }

  @Test
  func providerStateIsNeverIndexedByFTS() throws {
    // given — an anchor whose issuer is a token FTS would happily index if it were fed one
    let fixture = try stateFixture()
    _ = try insertAnchor(
      fixture,
      issuer: "zzzsecretissuer".databaseValue,
      payload: Self.binaryPayload.databaseValue
    )

    // when
    let issuerHits = try fixture.queue.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM messages_fts WHERE messages_fts MATCH ?",
        arguments: ["zzzsecretissuer"]
      )
    }
    let contentHits = try fixture.queue.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM messages_fts WHERE messages_fts MATCH ?",
        arguments: ["summarise"]
      )
    }

    // then — the index reaches the textual column and nothing else
    #expect(issuerHits == 0)
    #expect(contentHits == 1)
  }
}
