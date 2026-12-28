import ClawTestSupport
import ClawWorkspace
import Foundation
import Testing

@testable import ClawAgent
@testable import ClawCore

@Suite
struct JournalContextTests {
  @Test
  func journalPreservesCleanTurnAndSensitiveMemory() throws {
    // given
    let root = try makeTemporaryRoot(prefix: "journal-context")
    defer {
      try? FileManager.default.removeItem(at: root)
    }
    let files = FileSystemJournalFiles(root: root)
    try files.append(day: JournalDay.containing(.distantPast, timeZone: .gmt), text: "journal note")
    let memory = MemoryItem(
      id: 1,
      text: "highSensitivityMemory",
      kind: .project,
      sensitivity: .high,
      importance: .normal,
      source: .owner,
      sessionID: nil,
      createdAt: .distantPast
    )
    let builder = makeBuilder(
      files: files,
      policy: Self.berlinPolicy,
      memoryStore: FakeMemoryStore(items: [memory])
    )

    // when
    let result = try builder.assemble(snapshot: snapshot(), sessionID: 42, origin: .interactive)
    let text = result.messages.map(\.content.text).joined()
    let journalOnly = try makeBuilder(files: files, policy: Self.berlinPolicy).assemble(
      snapshot: snapshot(history: []),
      sessionID: 42,
      origin: .interactive
    )

    // then
    #expect(text.contains("journal note"))
    #expect(text.contains("highSensitivityMemory"))
    #expect(text.contains("archive answer"))
    #expect(text.contains("label=\"journal\""))
    #expect(journalOnly.hasPrivateDataAccess)
    #expect(result.hasPinnedLessons == false)
    #expect(
      TurnTrust(
        session: SessionTrust(isTainted: false, hasPrivateData: false),
        context: result,
        toolDefinitions: []
      ).ingestedUntrusted == false
    )
  }

  @Test(arguments: ["disabled", "nonowner", "scheduled"])
  func excludedScopeDoesNotReadJournal(scope: String) throws {
    // given
    let policy = JournalPolicy(
      enabled: scope != "disabled",
      ownerUserID: 42,
      timeZoneID: "UTC"
    )
    let key = SessionKey.telegramDM(chatID: scope == "nonowner" ? 43 : 42)
    let origin: RunOrigin = scope == "scheduled" ? .scheduled : .interactive
    let builder = makeBuilder(files: ForbiddenJournalReads(), policy: policy)

    // when
    let result = try builder.assemble(snapshot: snapshot(key: key), sessionID: 42, origin: origin)

    // then
    #expect(result.messages.map(\.content.text).joined().contains("journal note") == false)
  }
}

// MARK: - Fixtures

private extension JournalContextTests {
  static let berlinPolicy = JournalPolicy(
    enabled: true,
    ownerUserID: 42,
    timeZoneID: "Europe/Berlin"
  )

  func makeBuilder(
    files: any JournalFiles,
    policy: JournalPolicy,
    instant: Date = .distantPast,
    inputCap: Int = 20_000,
    memoryStore: FakeMemoryStore = FakeMemoryStore()
  ) -> ContextBuilder {
    ContextBuilder(
      systemPrompt: "policy",
      workspace: FakeWorkspace(),
      memoryStore: memoryStore,
      retriever: JournalRetriever(),
      budget: ContextBudget(
        inputCapGraphemes: inputCap,
        userFileCap: 100,
        memoryFileCap: 100,
        itemsCap: 200,
        historyCap: 200,
        recallCap: 200,
        skillsCap: 0,
        recallHitCap: 200
      ),
      journalFiles: files,
      journalPolicy: policy,
      now: {
        instant
      }
    )
  }

  func snapshot(
    key: String = SessionKey.telegramDM(chatID: 42),
    history: [StoredMessage] = [
      StoredMessage(role: .user, content: "current question", provenance: .trusted),
    ]
  ) -> SessionContextSnapshot {
    SessionContextSnapshot(
      sessionKey: key,
      history: history,
      historyMessageIDs: [],
      windowStartMessageID: 0,
      isTainted: false,
      hasPrivateData: false
    )
  }
}

private struct JournalRetriever: Retriever {
  func searchRelevantMessages(
    query: String,
    currentSessionID: Int64,
    restrictToSessionID: Int64?,
    windowStartMessageID: Int64?,
    excludedMessageIDs: [Int64],
    limit: Int
  ) throws(StoreError) -> [RecallHit] {
    [
      RecallHit(
        id: 1,
        sessionID: 1,
        role: .assistant,
        content: "archive answer",
        score: RecallScore(value: 1),
        createdAt: .distantPast
      ),
    ]
  }
}

private struct ForbiddenJournalReads: JournalFiles {
  func load(day: JournalDay) -> JournalFileSnapshot {
    Issue.record("Excluded scope performed journal IO")
    return JournalFileSnapshot(day: day, text: "journal note", outcome: .present)
  }

  func append(day: JournalDay, text: String) throws {}
  func delete(day: JournalDay) throws {}
  func recentDays(limit: Int) throws -> [JournalDay] {
    []
  }
}
