import ClawCore
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawData

@Suite
struct UsageStoreTests {
  @Test
  func aRecordNamingAnUnknownRunSurfacesTheFailureRatherThanBeingSilenced() throws {
    // given — the conflict clause silences a repeated call identity and nothing else; a corrupt
    // row must not reach the caller wearing the same "already recorded, nothing to do" face
    let env = try Self.fixture()

    // when / then — the failure keeps its cause, so a seam that collapsed every failure into one
    // opaque case would not read as a pass
    #expect {
      try env.usage.recordUsage(
        Self.usage(callID: "call-orphan", runID: 9999, sessionID: env.sessionID)
      )
    } throws: { error in
      guard let storeError = error as? StoreError, case .unexpected(let message) = storeError else {
        return false
      }
      return message.contains("FOREIGN KEY constraint failed")
    }
    #expect(try Self.rowCount(env.queue) == 0)
  }
}

// MARK: - Fixture

private extension UsageStoreTests {
  struct Fixture {
    let queue: DatabaseQueue
    let usage: UsageStoreGRDB
    let sessionID: Int64
  }

  static let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

  static func fixture() throws -> Fixture {
    let queue = try TestDatabase.make()
    let claim = try SessionMessageStoreGRDB(writer: queue).claimAndPersistInbound(
      InboundMessage(
        updateID: 1,
        sessionKey: SessionKey.telegramDM(chatID: 42),
        chatID: 42,
        userID: 42,
        text: "seed",
        isEdited: false,
        journalAdmission: nil,
        ts: fixedNow
      )
    )
    return Fixture(
      queue: queue,
      usage: UsageStoreGRDB(writer: queue),
      sessionID: try #require(claim.sessionID)
    )
  }

  static func usage(
    callID: String,
    runID: Int64?,
    sessionID: Int64,
    promptTokens: Int = 10,
    isEstimated: Bool = false
  ) -> ProviderUsage {
    ProviderUsage(
      providerCallID: ProviderCallID(rawValue: callID),
      runID: runID,
      sessionID: sessionID,
      model: "m",
      promptTokens: promptTokens,
      completionTokens: 5,
      costUSD: 0.002,
      costSource: .providerReturned,
      isEstimated: isEstimated,
      ts: fixedNow
    )
  }

  static func rowCount(_ queue: DatabaseQueue) throws -> Int {
    try queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM provider_usage") ?? -1
    }
  }
}
