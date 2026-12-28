import ClawCore
import ClawData
import Foundation
import Testing

@testable import ClawGateway

@Suite
struct MemoryDeleteLifecycleTests {
  @Test
  func deleteParkedAfterRememberReplacesItSoYesDeletesInsteadOfSaving() async throws {
    // given
    let harness = try MemoryRoutingHarness.make()
    let seeded = try harness.seedItem(text: "seeded fact", kind: .user, day: 86_400)
    _ = await harness.router.handle(
      rawUpdate: textUpdate(id: 1, from: 42, text: "/remember new fact")
    )
    _ = await harness.router.handle(
      rawUpdate: textUpdate(id: 2, from: 42, text: "/memory delete \(seeded.id)")
    )

    // when
    let outcome = await harness.router.handle(rawUpdate: textUpdate(id: 3, from: 42, text: "yes"))

    // then
    #expect(outcome == .processed)
    #expect(try harness.memory.get(id: seeded.id) == nil)
    #expect(try harness.memoryItemCount() == 0)
    #expect(try harness.auditActions().contains(AuditAction.memoryDelete.rawValue))
    #expect(
      try harness.auditActions().filter { action in
        action == AuditAction.memoryWrite.rawValue
      }
      .count == 1
    )
    let sent = await harness.transport.sent
    #expect(sent.last?.text == MemoryReplies.deleted(id: seeded.id))
    #expect(await harness.dispatcher.calls.isEmpty)
  }
}
