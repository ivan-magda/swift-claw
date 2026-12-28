import ClawTestSupport
import Foundation
import Synchronization
import Testing

@testable import ClawCore

/// The suite's time limit is a deadlock guard, never a synchronization mechanism: every wakeup a
/// test needs is driven by a gate, by the stream's own bookkeeping, or by the producer reporting, so
/// a lost resume fails here loudly instead of wedging the run.
@Suite(.timeLimit(.minutes(1)))
enum LLMEventStreamTests {
  // MARK: - Cancellation

  @Suite
  struct Cancellation {
    @Test
    func unwindsAProducerBlockedOnAFullEventChannel() async throws {
      // given a producer parked on a delta the full channel cannot admit
      let blockedSendFailed = Mutex(false)
      let stream = LLMEventStream.make(limits: tinyLimits) { sink in
        try? await sink.sendDelta("first")
        try? await sink.sendDelta("second")
        do {
          try await sink.sendDelta("third")
        } catch {
          blockedSendFailed.withLock { current in
            current = true
          }
        }
        return .cancelled(.mayHaveStarted(observing: 1))
      }
      await waitUntil("the third delta parks on the full channel") {
        stream.suspendedDeltaSenderCount == 1
      }

      // when the holder cancels and joins
      let terminal = await stream.cancelAndAwait()

      // then the parked producer was resumed rather than stranded, so the join could not deadlock
      #expect(terminal == .cancelled(.mayHaveStarted(observedCompletionTokens: 1)))
      #expect(
        blockedSendFailed.withLock { current in
          current
        }
      )
      #expect(stream.suspendedDeltaSenderCount == 0)
    }

    @Test
    func cancellationImmediatelyBeforeTheTerminalCommitWins() async throws {
      // given a producer holding a whole reply it has not yet reported
      let readyToCommit = AsyncGate()
      let mayCommit = AsyncGate()
      defer { mayCommit.open() }
      let stream = LLMEventStream.make { _ in
        readyToCommit.open()
        await mayCommit.waitIgnoringCancellation()
        return .completed(wholeReply)
      }
      await readyToCommit.wait()

      // when cancellation lands first and only then does the producer insist it completed
      stream.cancel()
      mayCommit.open()
      let terminal = await stream.awaitTermination()

      // then cancellation wins, no terminal event was reserved, and the tokens seen are reported
      #expect(terminal == .cancelled(.mayHaveStarted(observedCompletionTokens: 7)))
      #expect(try await collect(stream).isEmpty)
    }

    @Test
    func cancellationImmediatelyAfterTheTerminalCommitIsANoOp() async throws {
      // given a stream whose terminal has provably landed
      let stream = LLMEventStream.make { _ in
        .completed(wholeReply)
      }
      let committed = await stream.awaitTermination()

      // when cancellation arrives afterwards
      stream.cancel()

      // then completion stands, and the reserved terminal event is still delivered
      #expect(committed == .completed(wholeReply))
      #expect(await stream.awaitTermination() == .completed(wholeReply))
      #expect(try await collect(stream) == [wholeReplyEvent])
    }
  }

  // MARK: - Joining

  @Suite
  struct Joining {
    @Test
    func joinersResumeOnlyAfterTheProducerReturnsFromCleanup() async throws {
      // given a producer whose cleanup — standing in for joining a nested HTTP exchange — is held
      let cleanupStarted = AsyncGate()
      let cleanupMayReturn = AsyncGate()
      defer { cleanupMayReturn.open() }
      let cleanupReturned = Mutex(false)
      let stream = LLMEventStream.make { _ in
        cleanupStarted.open()
        await cleanupMayReturn.waitIgnoringCancellation()
        cleanupReturned.withLock { current in
          current = true
        }
        return .cancelled(.notStarted)
      }
      let joiner = Task {
        await stream.awaitTermination()
      }
      await waitUntil("the joiner parks") {
        stream.parkedJoinerCount == 1
      }

      // when cancellation is signalled and the producer enters cleanup it cannot yet leave
      stream.cancel()
      await cleanupStarted.wait()

      // then the decided cancellation has not released the joiner: releasing it is the producer's
      // last act, so a joiner still parked here is the whole guarantee
      #expect(stream.parkedJoinerCount == 1)
      #expect(
        cleanupReturned.withLock { current in
          !current
        }
      )

      // when cleanup returns
      cleanupMayReturn.open()

      // then the joiner resumes, and only then
      #expect(await joiner.value == .cancelled(.notStarted))
      #expect(
        cleanupReturned.withLock { current in
          current
        }
      )
    }
  }

  // MARK: - Terminal reservation

  @Suite
  struct TerminalReservation {
    @Test
    func commitsAMaximumSizeTerminalAgainstAFullDeltaQueue() async throws {
      // given a full delta queue and a reply that exactly fills the terminal reservation
      let maximumReply = ChatResponse(
        content: String(repeating: "z", count: 128),
        finishReason: "stop",
        usage: nil,
        costFromProvider: nil
      )
      let stream = LLMEventStream.make(limits: tinyLimits) { sink in
        try? await sink.sendDelta("first")
        try? await sink.sendDelta("second")
        return .completed(maximumReply)
      }

      // when the holder joins without draining a single delta first
      let terminal = await stream.awaitTermination()

      // then the reservation carried the terminal past a queue with no room left in it
      #expect(terminal == .completed(maximumReply))
      let events = try await collect(stream)
      #expect(events == [.delta("first"), .delta("second"), .finished(maximumReply)])
    }
  }
}

// MARK: - Support

/// A queue budgeted for two deltas across sixty-four bytes, so a five-byte delta charges the
/// thirty-two-byte slot and two of them leave no room at all.
private let tinyLimits = LLMEventBufferLimits(
  maximumDeltaCount: 2,
  maximumDeltaBytes: 64,
  reservedTerminalBytes: 128
)

private let wholeReply = ChatResponse(
  content: "hello",
  finishReason: "stop",
  usage: ChatUsage(promptTokens: 3, completionTokens: 7, totalTokens: 10),
  costFromProvider: nil
)

/// The terminal a completed inference reserves: the reply itself, not a restatement of it.
private let wholeReplyEvent = StreamEvent.finished(wholeReply)

private func collect(_ stream: LLMEventStream) async throws -> [StreamEvent] {
  var received: [StreamEvent] = []
  for try await event in stream {
    received.append(event)
  }
  return received
}
