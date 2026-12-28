import ClawTestSupport
import Testing

@testable import ClawAgent
@testable import ClawCore

/// Fires the deadline the instant the child sleeps.
private var instantDeadlineClock: ScriptedClock {
  ScriptedClock { _ in }
}

/// The streaming runtime's consumer, reduced to what a coordinator test needs: read to the terminal,
/// claim the race on it, and defer everything else — content included — to the stream's own join.
private let consumeToTerminal:
  @Sendable (_ stream: LLMEventStream, _ box: ProviderRaceBox)
    async -> StreamConsumerOutcome = {
      stream,
      box in
      do {
        for try await event in stream {
          try Task.checkCancellation()
          switch event {
          case .delta:
            continue
          case .progress:
            continue
          case .finished:
            _ = box.claim(.provider)
            return .completed
          }
        }
        return .cut
      } catch {
        return .cut
      }
    }

private let noAuxiliary: @Sendable (_ box: ProviderRaceBox) async -> Void = { _ in }

@Suite
struct ProviderDeadlineCoordinatorTests {
  @Test(.timeLimit(.minutes(1)))
  func theCoordinatorDoesNotReturnBeforeANonCooperativeProducerJoins() async throws {
    // given a provider that accounts for its partial result only after cancellation
    let cancelled = AsyncGate()
    let release = AsyncGate()
    let stream = LLMEventStream.make { sink in
      try? await sink.sendDelta("partial")
      await suspendUntilCancelled()
      cancelled.open()
      await release.waitIgnoringCancellation()
      return .cancelled(.mayHaveStarted(observing: 99))
    }

    // when
    let task = Task {
      await ProviderDeadlineCoordinator.raceStreaming(
        stream: stream,
        deadlineSeconds: 180,
        clock: instantDeadlineClock,
        consume: consumeToTerminal,
        auxiliary: noAuxiliary
      )
    }
    let sawCancellation = await cancelled.waitUntilOpen()
    release.open()
    stream.cancel()
    let outcome = await task.value

    // then only the joined producer could have supplied this accounting
    #expect(sawCancellation)
    guard case .timedOut(let accounting) = outcome else {
      Issue.record("Expected a deadline with the producer's final usage")
      return
    }
    #expect(accounting == .mayHaveStarted(observedCompletionTokens: 99))
  }
}
