import ClawTestSupport
import Testing

@testable import ClawAgent
@testable import ClawCore

/// Either fail at handoff or hold the producer after the first fragment.
private actor StreamingProvider: LLMProvider {
  let failure: ProviderFailure?
  nonisolated let cancelled = AsyncGate()
  nonisolated let release = AsyncGate()
  private(set) var completeCalls = 0
  private(set) var streamCalls = 0

  init(failure: ProviderFailure? = nil) {
    self.failure = failure
  }

  func complete(request: ChatRequest) async throws -> ChatResponse {
    completeCalls += 1
    return okResponse(content: "blocking fallback")
  }

  nonisolated func stream(request: ChatRequest) -> LLMEventStream {
    LLMEventStream.make { sink in
      await self.produce(into: sink)
    }
  }
}

// MARK: - Provider Script

private extension StreamingProvider {
  func produce(into sink: LLMEventSink) async -> LLMStreamTermination {
    streamCalls += 1
    if let failure {
      return .failed(failure)
    }
    try? await sink.sendDelta("partial")
    await release.wait()
    if Task.isCancelled {
      cancelled.open()
      return .cancelled(.mayHaveStarted(observing: 0))
    }
    return .completed(okResponse(content: "complete answer"))
  }
}

private struct BlockingDrafts: RichDraftStreaming {
  let draftStarted = AsyncGate()
  let release = AsyncGate()

  func sendDraft(chatID: Int64, draftID: Int64, markdown: String) async -> Bool {
    draftStarted.open()
    await release.wait()
    return true
  }
}

@Suite
struct AgentRuntimeStreamingTests {
  @Test
  func externalCancellationNeverCompletesWithPartialContent() async throws {
    // given
    let provider = StreamingProvider()
    let drafts = BlockingDrafts()
    let runtime = makeRuntime(
      provider: provider,
      drafts: drafts,
      streamingEnabled: true,
      clock: ScriptedClock.compressed(parkingAt: .seconds(10))
    )

    // when the first draft proves the runtime has consumed the partial answer
    let turn = Task {
      try await runtime.runTurn(
        makeTurnRequest(runID: 1, sessionID: 2, chatID: 3, context: makeBuildResult())
      )
    }
    let delivered = await drafts.draftStarted.waitUntilOpen()
    turn.cancel()
    drafts.release.open()
    let cancelled = await provider.cancelled.waitUntilOpen()
    provider.release.open()
    let outcome = try await turn.value

    // then
    #expect(delivered)
    #expect(cancelled)
    let (kind, _) = try requireDegraded(outcome.result)
    #expect(kind == .providerUnavailable)
  }

  @Test
  func expectedWireModelRejectsUnexpectedOutboundModelBeforeDispatch() async throws {
    // given
    let provider = StreamingProvider()
    provider.release.open()
    let runtime = makeRuntime(
      provider: provider,
      model: "unexpected-wire-model",
      streamingEnabled: true,
      expectedWireModel: "gpt-5.6-sol"
    )

    // when
    let outcome = try await runtime.runTurn(
      makeTurnRequest(runID: 1, sessionID: 2, chatID: 3, context: makeBuildResult())
    )

    // then
    let (kind, usage) = try requireDegraded(outcome.result)
    #expect(kind == .providerUnavailable)
    #expect(outcome.attemptDiagnostics.failureCause == .modelIdentityMismatch)
    #expect(usage == nil)
    #expect(await provider.streamCalls == 0)
    #expect(
      outcome.attemptDiagnostics.modelObservations == [
        ModelRoundTripObservation(outboundModel: "unexpected-wire-model", terminalModel: nil),
      ]
    )
  }

  @Test
  func postSendStreamFailureDegradesWithoutBlockingFallback() async throws {
    // given — a typed mid-stream transport drop may already have generated tokens, so a conservative
    // row is owed and the cause is not re-attempted on the buffered path
    let provider = StreamingProvider(
      failure: ProviderFailure(
        cause: .transportFailure(message: "drop"),
        accounting: .mayHaveStarted(observing: 0)
      )
    )
    let runtime = makeRuntime(provider: provider, streamingEnabled: true)

    // when
    let outcome = try await runtime.runTurn(
      makeTurnRequest(
        runID: 1,
        sessionID: 2,
        chatID: 3,
        context: makeBuildResult()
      )
    )

    // then
    let (kind, usage) = try requireDegraded(outcome.result)
    #expect(kind == .providerUnavailable)
    #expect(try #require(usage).isEstimated)
    #expect(await provider.completeCalls == 0)
    #expect(outcome.attemptDiagnostics.failureCause == .transportFailure)
  }
}
