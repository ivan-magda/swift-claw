import Foundation
import Testing

@testable import ClawAgent
@testable import ClawCore

@Suite("ContextBuilder")
struct ContextBuilderTests {
  @Test
  func taintedSnapshotExcludesHighSensitivityMemoryAndSetsPrivateAccessForInjectedItems() throws {
    // given
    let high = memory(id: 1, text: "secret", sensitivity: .high, importance: .high)
    let normal = memory(id: 2, text: "normal fact", sensitivity: .normal, importance: .normal)
    let memoryStore = FakeMemoryStore(items: [high, normal])
    let builder = makeBuilder(memoryStore: memoryStore)
    let snapshot = SessionContextSnapshot(
      sessionKey: SessionKey.telegramDM(chatID: 42),
      history: [StoredMessage(role: .user, content: "question", provenance: .trusted)],
      historyMessageIDs: [44],
      windowStartMessageID: 0,
      isTainted: true,
      hasPrivateData: false
    )

    // when
    let result = try builder.assemble(snapshot: snapshot, sessionID: 42, origin: .interactive)

    // then
    #expect(memoryStore.fetchRankedCalls == [true])
    let untrusted = try #require(
      result.messages.first { message in
        message.role == .user
      }
    ).content
      .text
    #expect(untrusted.contains("normal fact"))
    #expect(untrusted.contains("secret") == false)
    #expect(result.hasPrivateDataAccess)
  }

  @Test
  func groupModeRestrictsRecallToTheTopicSession() throws {
    // given — a snapshot whose key says the conversation is a forum topic
    let retriever = FakeRetriever()
    let builder = makeBuilder(retriever: retriever)
    let snapshot = SessionContextSnapshot(
      sessionKey: SessionKey.telegramTopic(chatID: -1_001, threadID: 11),
      history: [StoredMessage(role: .user, content: "latest query", provenance: .trusted)],
      historyMessageIDs: [10],
      windowStartMessageID: 7,
      isTainted: false,
      hasPrivateData: false
    )

    // when
    _ = try builder.assemble(snapshot: snapshot, sessionID: 77, origin: .interactive)

    // then — the search never reaches another topic's rows
    let call = try #require(retriever.calls.first)
    #expect(call.restrictToSessionID == 77)
  }

  @Test
  func triggerMessageSurvivesWhenBudgetCannotFitIt() throws {
    // given
    let budget = ContextBudget(
      inputCapGraphemes: 60,
      userFileCap: 1,
      memoryFileCap: 1,
      itemsCap: 1,
      historyCap: 4,
      recallCap: 1,
      skillsCap: 1,
      recallHitCap: 1
    )
    let builder = makeBuilder(budget: budget)
    let snapshot = SessionContextSnapshot(
      sessionKey: SessionKey.telegramDM(chatID: 42),
      history: [
        StoredMessage(role: .user, content: "what is the meaning of this", provenance: .trusted),
      ],
      historyMessageIDs: [7],
      windowStartMessageID: 0,
      isTainted: false,
      hasPrivateData: false
    )

    // when
    let result = try builder.assemble(snapshot: snapshot, sessionID: 42, origin: .interactive)

    // then
    #expect(result.messages.last?.role == .user)
    #expect(result.messages.last?.content.text == "what is the meaning of this")
  }
}

private func makeBuilder(
  policyStaticSubhash: String = "",
  workspace: FakeWorkspace = FakeWorkspace(),
  memoryStore: FakeMemoryStore = FakeMemoryStore(),
  retriever: FakeRetriever = FakeRetriever(),
  budget: ContextBudget = .default
) -> ContextBuilder {
  ContextBuilder(
    systemPrompt: "system policy",
    proactiveSystemPrompt: "proactive policy",
    workspace: workspace,
    memoryStore: memoryStore,
    retriever: retriever,
    budget: budget,
    journalFiles: nil,
    journalPolicy: .disabled,
    policyStaticSubhash: policyStaticSubhash,
    now: {
      Date(timeIntervalSince1970: 0)
    }
  )
}

private func memory(
  id: Int64,
  text: String,
  sensitivity: Sensitivity = .normal,
  importance: Importance
) -> MemoryItem {
  MemoryItem(
    id: id,
    text: text,
    kind: .project,
    sensitivity: sensitivity,
    importance: importance,
    source: .owner,
    sessionID: nil,
    createdAt: Date(timeIntervalSince1970: Double(id))
  )
}

private final class FakeRetriever: Retriever, @unchecked Sendable {
  struct Call: Sendable, Equatable {
    let query: String
    let currentSessionID: Int64
    let restrictToSessionID: Int64?
    let windowStartMessageID: Int64?
    let excludedMessageIDs: [Int64]
    let limit: Int
  }

  private let hits: [RecallHit]
  private(set) var calls: [Call] = []

  init(hits: [RecallHit] = []) {
    self.hits = hits
  }

  func searchRelevantMessages(
    query: String,
    currentSessionID: Int64,
    restrictToSessionID: Int64?,
    windowStartMessageID: Int64?,
    excludedMessageIDs: [Int64],
    limit: Int
  ) throws(StoreError) -> [RecallHit] {
    calls.append(
      Call(
        query: query,
        currentSessionID: currentSessionID,
        restrictToSessionID: restrictToSessionID,
        windowStartMessageID: windowStartMessageID,
        excludedMessageIDs: excludedMessageIDs,
        limit: limit
      )
    )
    return Array(hits.prefix(limit))
  }
}
