import ClawCore
import ClawTestSupport
import Foundation
import Testing

/// The owning-session races the provider inherits from `LLMEventStream`: `stream` returns
/// synchronously, cancellation before the handoff owes no debit, consumer abandonment is
/// conservative, a committed completion wins a later cancellation, and repeated joins agree. Every
/// wait is a manual gate or a scripted clock, so nothing here races real time.
@Suite
struct ChatGPTResponsesProviderCancellationTests {
  @Test(.timeLimit(.minutes(1)))
  func rotatedCredentialsSplitAcrossProgressAreRedacted() async throws {
    // given — a clean 401 rotates credentials before the only successful inference begins
    let hold = ScriptedStreamHold()
    defer { hold.release.open() }
    let progressSeen = AsyncGate()
    let credentials = RotatingProgressCredentialSource()
    let frames = [
      Fixtures.event(
        #"""
        {"type":"response.output_item.added","output_index":0,\#
        "item":{"type":"message","phase":"commentary"}}
        """#
      ),
      Fixtures.event(
        #"""
        {"type":"response.output_text.delta","output_index":0,\#
        "delta":"Using oauth-old-"}
        """#
      ),
      Fixtures.event(
        #"""
        {"type":"response.output_text.delta","output_index":0,\#
        "delta":"synthetic and oauth-new-\u0000"}
        """#
      ),
      Fixtures.event(
        #"""
        {"type":"response.output_text.delta","output_index":0,\#
        "delta":"synthetic safely"}
        """#
      ),
    ]
    let harness = ProviderHarness(
      steps: [
        .stream(Support.head(401), Fixtures.errorBody("expired")),
        .streamThenBlock(okHead, frames, hold),
      ],
      credentials: credentials
    )
    let request = ChatRequest(
      model: "gpt-5",
      messages: plainRequest.messages,
      maxOutputTokens: 256,
      progressExplanationsEnabled: true
    )
    let stream = harness.provider.stream(request: request)
    let reader = Task { () -> String in
      var displayed = ""
      do {
        for try await event in stream {
          if case .progress(let progress) = event {
            switch progress.text {
            case .append(let text):
              displayed += text
            case .replace(let text):
              displayed = text
            case .complete:
              break
            }
            if displayed.contains("safely") {
              progressSeen.open()
            }
          } else if case .delta = event {
            Issue.record("progress became answer text")
          }
        }
      } catch {
        Issue.record("unexpected progress reader failure: \(error)")
      }
      return displayed
    }

    // when — only a real display event signals readiness; the watchdog bounds missing progress
    let sawProgress = await progressSeen.waitUntilOpen()
    await hold.started.wait()
    stream.cancel()
    let joiner = Task {
      await stream.awaitTermination()
    }
    hold.release.open()
    let terminal = await joiner.value
    let displayed = await reader.value

    // then — progress alone retains conservative exposure, while cleanup owns the nested producer
    #expect(sawProgress)
    #expect(terminal == .cancelled(.mayHaveStarted(observing: 0)))
    #expect(displayed.contains("oauth-old-synthetic") == false)
    #expect(displayed.contains("oauth-new-synthetic") == false)
    #expect(displayed.components(separatedBy: SecretRedactor.replacement).count == 3)
    #expect(await harness.http.recorded.count == 2)
  }

  @Test(.timeLimit(.minutes(1)))
  func streamedToolArgumentsCrossingTheLocalLimitCancelAndJoinTheHTTPProducer() async throws {
    // given — there is no owner-visible text. The streamed function arguments alone exceed the
    // cap while the HTTP producer remains live and cancellation-noncooperative behind the hold.
    let hold = ScriptedStreamHold()
    let argumentEvents = [
      Fixtures.event(
        #"""
        {"type":"response.output_item.added","output_index":0,\#
        "item":{"id":"fc_1","type":"function_call","call_id":"call_a","name":"clock"}}
        """#
      ),
      Fixtures.event(
        #"""
        {"type":"response.function_call_arguments.delta","output_index":0,\#
        "item_id":"fc_1","call_id":"call_a","delta":"{\"abcdef\":1}"}
        """#
      ),
    ]
    let harness = ProviderHarness(
      steps: [.streamThenBlock(okHead, argumentEvents, hold)],
      retryBudget: 1
    )
    let limiter = AttemptOutputLimiter(
      limits: AttemptOutputLimits(maximumUTF8Bytes: 4, maximumGraphemes: 4)
    )
    let request = ChatRequest(
      model: "gpt-5",
      messages: [ChatMessage(role: .user, content: "hello")],
      maxOutputTokens: 256,
      tools: [Support.clockTool],
      outputScope: limiter.beginRound()
    )
    let completion = CompletionFlag()

    // when
    let task = Task {
      do {
        _ = try await harness.provider.complete(request: request)
        Issue.record("expected local output limit")
        return ProviderFailure(
          cause: .terminal(status: nil, message: "test"),
          accounting: .notStarted
        )
      } catch let failure as ProviderFailure {
        await completion.markDone()
        return failure
      } catch {
        Issue.record("expected ProviderFailure, got \(error)")
        return ProviderFailure(
          cause: .terminal(status: nil, message: "test"),
          accounting: .notStarted
        )
      }
    }
    await hold.started.wait()
    await Task.yield()
    let returnedBeforeJoin = await completion.done
    hold.release.open()
    let failure = await task.value

    // then — a provider that only charges visible text would not fail; a provider that cancels but
    // does not join would return while the deliberately held producer is still alive.
    #expect(returnedBeforeJoin == false)
    #expect(failure.cause == .localOutputLimit)
    guard case .mayHaveStarted(let observedTokens) = failure.accounting else {
      Issue.record("expected conservative accounting after streamed arguments")
      return
    }
    #expect(observedTokens > 0)
    #expect(limiter.counts.utf8Bytes == 12)
    #expect(limiter.counts.limitExceeded)
  }
}

// MARK: - Test doubles

private actor RotatingProgressCredentialSource: LLMCredentialSource {
  private var generation: UInt64 = 0

  func authorization() async throws -> LLMRequestAuthorization {
    let token = generation == 0 ? "oauth-old-synthetic" : "oauth-new-synthetic"
    return LLMRequestAuthorization(
      headers: ["Authorization": "Bearer \(token)"],
      redactionValues: [token],
      generation: LLMCredentialGeneration(value: generation)
    )
  }

  func reject(generation: LLMCredentialGeneration, disposition: LLMCredentialRejection) async {
    if generation.value == self.generation, disposition == .refresh {
      self.generation += 1
    }
  }

  func shutdown() async throws {}
}

// MARK: - Shared support

private typealias Support = ChatGPTProviderTestSupport
private typealias ProviderHarness = Support.Harness
private typealias Fixtures = Support.Fixtures

private let okHead = Support.okHead
private let plainRequest = Support.plainRequest
