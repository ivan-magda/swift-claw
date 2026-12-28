import ClawTestSupport
import Testing

@testable import ClawCore

/// The suite's time limit is a deadlock guard, never a synchronization mechanism: every wakeup a
/// test needs is driven by a gate or by the channel itself, so a lost resume fails here loudly
/// instead of wedging the run.
@Suite(.timeLimit(.minutes(1)))
enum BoundedAsyncChannelTests {
  // MARK: - Termination

  @Suite
  struct Termination {
    @Test
    func finishWakesEveryParkedProducer() async throws {
      // given two producers parked on a full channel
      let channel = BoundedAsyncChannel<Int>(capacity: 1)
      try await channel.send(1)
      let second = Task {
        try await channel.send(2)
      }
      await waitUntil("the first producer parks") {
        channel.suspendedSenderCount == 1
      }
      let third = Task {
        try await channel.send(3)
      }
      await waitUntil("the second producer parks") {
        channel.suspendedSenderCount == 2
      }

      // when
      channel.finish()

      // then every parked producer is resumed, not only the head of the queue
      await #expect(throws: BoundedAsyncChannelError.channelFinished) {
        try await second.value
      }
      await #expect(throws: BoundedAsyncChannelError.channelFinished) {
        try await third.value
      }
      #expect(channel.suspendedSenderCount == 0)
    }
  }

  // MARK: - Cancellation

  @Suite
  struct Cancellation {
    @Test
    func settlesASendRacingCancellationExactlyOnce() async throws {
      // given a producer and its canceller released at the same instant, so cancellation may land
      // before, during, or after the send registers its waiter
      let channel = BoundedAsyncChannel<Int>(capacity: 1)
      try await channel.send(1)
      let start = AsyncGate()
      let producer = Task {
        await start.wait()
        try await channel.send(2)
      }
      let canceller = Task {
        await start.wait()
        producer.cancel()
      }

      // when
      start.open()
      await canceller.value

      // then the send settles exactly once whichever side wins: a lost resume would hang here and
      // a double resume would trap
      await #expect(throws: CancellationError.self) {
        try await producer.value
      }
      #expect(channel.suspendedSenderCount == 0)

      // and the channel survives the race with its accepted element intact
      channel.finish()
      let received = try await collect(channel)
      #expect(received == [1])
    }

    @Test
    func settlesAReceiveRacingCancellationExactlyOnce() async throws {
      // given a consumer and its canceller released at the same instant on an empty channel
      let channel = BoundedAsyncChannel<Int>(capacity: 1)
      let start = AsyncGate()
      let consumer = Task { () -> Int? in
        await start.wait()
        var iterator = channel.makeAsyncIterator()
        return try await iterator.next()
      }
      let canceller = Task {
        await start.wait()
        consumer.cancel()
      }

      // when
      start.open()
      await canceller.value

      // then
      await #expect(throws: CancellationError.self) {
        try await consumer.value
      }
      #expect(channel.suspendedReceiverCount == 0)
    }
  }
}

private func collect<Element: Sendable>(
  _ channel: BoundedAsyncChannel<Element>
) async throws -> [Element] {
  var received: [Element] = []
  for try await element in channel {
    received.append(element)
  }
  return received
}
