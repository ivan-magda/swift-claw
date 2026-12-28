import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import Testing

@testable import ClawGateway

@Suite
struct ConfirmationResolutionTests {
  @Test
  func diskFullCommitFailureKeepsThePendingEntryForRetryAfterCleanup() async throws {
    // given
    struct DiskFullMemoryCommands: MemoryCommandStore {
      func applyRemember(
        updateID: Int64,
        item: NewMemoryItem,
        now: Date
      ) throws(StoreError) -> MemoryCommandResult {
        throw StoreError.diskFull
      }

      func applyForget(
        updateID: Int64,
        itemID: Int64,
        now: Date
      ) throws(StoreError) -> MemoryCommandResult {
        throw StoreError.diskFull
      }
    }

    let harness = try MemoryRoutingHarness.make(memoryCommands: DiskFullMemoryCommands())
    _ = await harness.router.handle(
      rawUpdate: textUpdate(id: 1, from: 42, text: "/remember project: ship 3a")
    )

    // when
    let outcome = await harness.router.handle(rawUpdate: textUpdate(id: 2, from: 42, text: "yes"))

    // then
    #expect(outcome == .storageFull)
    let sent = await harness.transport.sent
    #expect(sent.last?.text == Degradation.storageFull)
    let sessionID = try harness.ownerSessionID()
    #expect(await harness.pendingConfirmations.pending(sessionID: sessionID) != nil)
  }

  @Test
  func pendingLookupFailureFailsClosedInsteadOfLeakingAYesIntoATurn() async throws {
    // given
    let harness = try MemoryRoutingHarness.make {
      FakeSessionMessageStore(
        failures: [.findSession: .unexpected("lookup lost")],
        delegatingTo: $0
      )
    }
    _ = await harness.router.handle(
      rawUpdate: textUpdate(id: 1, from: 42, text: "/remember project: ship 3a")
    )

    // when
    let outcome = await harness.router.handle(rawUpdate: textUpdate(id: 2, from: 42, text: "yes"))

    // then
    #expect(outcome == .transientFailure)
    #expect(try harness.messageCount(content: "yes") == 0)
    #expect(try harness.memoryItemCount() == 0)
    let sessionID = try harness.ownerSessionID()
    #expect(await harness.pendingConfirmations.pending(sessionID: sessionID) != nil)
    #expect(await harness.dispatcher.calls.isEmpty)
  }
}
