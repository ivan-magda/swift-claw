import Testing

@testable import ClawGateway

@Suite
struct ForwardedTextRoutingTests {
  @Test
  func aForwardedCommandRunsAsAPlainTurn() async throws {
    // given — a post about another tool that opens with a command this bot also has
    let harness = try MemoryRoutingHarness.make()
    let post = "/new starts a fresh Claude Code session"

    // when
    let outcome = await harness.router.handle(
      rawUpdate: textUpdate(id: 1, from: 42, text: post, isForwarded: true)
    )

    // then
    #expect(outcome == .processed)
    #expect(try harness.messageCount(content: post) == 1)
  }

  @Test
  func aForwardedYesDropsTheParkedEntryInsteadOfConfirmingIt() async throws {
    // given
    let harness = try MemoryRoutingHarness.make()
    _ = await harness.router.handle(
      rawUpdate: textUpdate(id: 1, from: 42, text: "/remember project: ship 3a")
    )

    // when
    let outcome = await harness.router.handle(
      rawUpdate: textUpdate(id: 2, from: 42, text: "yes", isForwarded: true)
    )

    // then
    #expect(outcome == .processed)
    #expect(try harness.memoryItemCount() == 0)
    #expect(try harness.messageCount(content: "yes") == 1)
    let sessionID = try harness.ownerSessionID()
    #expect(await harness.pendingConfirmations.pending(sessionID: sessionID) == nil)
  }
}
