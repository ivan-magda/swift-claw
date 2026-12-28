import ClawTestSupport
import Testing

@testable import ClawAgent

@Suite(.timeLimit(.minutes(1)))
struct SessionLaneRegistryTests {
  @Test
  func cancelQueuedRunStillReachesItsBodyToSelfAbort() async {
    // given
    let registry = SessionLaneRegistry()
    let releaseFirst = AsyncGate()
    let finishedFirst = AsyncGate()
    let observedCancellation = AsyncGate()
    _ = await registry.enqueue(sessionID: 1, runID: 1) {
      await releaseFirst.wait()
      finishedFirst.open()
    }
    _ = await registry.enqueue(sessionID: 1, runID: 2) {
      // A cancelled turn must still run to close its durable row, in FIFO order.
      #expect(finishedFirst.isOpen)
      if Task.isCancelled {
        observedCancellation.open()
      }
    }

    // when
    await registry.cancel(runID: 2)
    releaseFirst.open()
    let result = await registry.drain(timeout: .seconds(30), clock: ContinuousClock())

    // then
    #expect(result == .drained)
    #expect(observedCancellation.isOpen)
    #expect(await registry.activeRunIDs().isEmpty)
  }

  @Test
  func staleCompletionDoesNotClearANewerTail() async throws {
    // given
    let registry = SessionLaneRegistry()
    let releaseHead = AsyncGate()
    let secondStarted = AsyncGate()
    let releaseSecond = AsyncGate()
    let secondFinished = AsyncGate()
    let thirdStarted = AsyncGate()
    let otherSessionRan = AsyncGate()
    defer { releaseSecond.open() }

    _ = await registry.enqueue(sessionID: 1, runID: 1) {
      await releaseHead.wait()
    }
    _ = await registry.enqueue(sessionID: 1, runID: 2) {
      secondStarted.open()
      await releaseSecond.wait()
      secondFinished.open()
    }

    // when the second turn starts, the first has finished and run its finalizer
    releaseHead.open()
    try #require(await secondStarted.waitUntilOpen())
    _ = await registry.enqueue(sessionID: 1, runID: 3) {
      #expect(secondFinished.isOpen)
      thirdStarted.open()
    }
    _ = await registry.enqueue(sessionID: 2, runID: 4) {
      otherSessionRan.open()
    }

    // then a different session can run while this one still has two outstanding turns
    try #require(await otherSessionRan.waitUntilOpen())
    releaseSecond.open()
    #expect(await registry.drain(timeout: .seconds(30), clock: ContinuousClock()) == .drained)
    #expect(thirdStarted.isOpen)
  }

  @Test
  func drainIgnoresCallerCancellationAndStaysBoundedByTheTimeout() async throws {
    // given
    let registry = SessionLaneRegistry()
    let turnHold = AsyncGate()
    let drainEntered = AsyncGate()
    let fireDeadline = AsyncGate()
    defer {
      fireDeadline.open()
      turnHold.open()
    }
    _ = await registry.enqueue(sessionID: 1, runID: 99) {
      await turnHold.wait()
    }
    let clock = ScriptedClock { _ in
      drainEntered.open()
      await fireDeadline.wait()
      #expect(!Task.isCancelled)
    }
    let drain = Task {
      await registry.drain(timeout: .seconds(30), clock: clock)
    }

    // when
    try #require(await drainEntered.waitUntilOpen())
    drain.cancel()
    fireDeadline.open()

    // then
    #expect(await drain.value == .timedOut(activeRunIDs: [99]))
    turnHold.open()
    #expect(await registry.drain(timeout: .seconds(30), clock: ContinuousClock()) == .drained)
  }
}
