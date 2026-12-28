import ClawTestSupport
import Foundation
import Testing

@testable import ClawCore
@testable import ClawLLM

@Suite
struct OpenAICompatibleProviderTests {
  @Test
  func mayHaveBeenSentTransportFailureIsNotRetried() async throws {
    // given — an ambiguous send a retry could double-charge; a success step waits behind it that the
    // provider must never reach
    let exec = ScriptedHTTPExecutor([
      .transportFailure(
        HTTPTransportFailure(disposition: .mayHaveBeenSent, safeMessage: "dropped")
      ),
      okStep(content: "must-not-be-reached"),
    ])
    let provider = makeProvider(config: makeConfig(retryBudget: 3), http: exec)

    // when
    await #expect {
      _ = try await provider.complete(request: sampleRequest)
    } throws: { error in
      // The attempt reached the transport and cannot be proven clean, so the failure carries
      // conservative accounting rather than being replayed.
      guard case .retryable(let status, _)? = ProviderError.cause(of: error) else {
        return false
      }
      return status == nil
        && ProviderFailureAccounting.classify(error) == .mayHaveStarted(observing: 0)
    }

    // then — exactly one dispatch; the queued success was never asked for
    #expect(await exec.recorded.count == 1)
  }

  @Test
  func streamPostSendFailureDoesNotRetryOrFallbackInsideProvider() async throws {
    // given
    let exec = ScriptedHTTPExecutor([
      .streamFailure(
        HTTPStreamHead(statusCode: 200, headers: [:]),
        [],
        ScriptedTransportFailure(message: "dropped after request")
      ),
    ])
    let provider = makeProvider(config: makeConfig(), http: exec)

    // when
    let (_, thrown, terminal) = await drain(provider.stream(request: sampleRequest))

    // then — the head was fine, so the failure came after the request was written: retryable, and
    // conservatively accounted since the model may already have generated
    let failure = try #require(thrown as? ProviderFailure)
    guard case .retryable(let status, let message) = failure.cause else {
      Issue.record("expected a retryable cause, got \(failure.cause)")
      return
    }
    #expect(status == nil)
    #expect(message.contains("dropped after request"))
    #expect(failure.accounting == .mayHaveStarted(observing: 0))
    #expect(terminal == .failed(failure))
    #expect(await exec.recorded.count == 1)
  }

  @Test
  func credentialHeadersOutsideTheAllowlistAreRefusedBeforeAnyRequest() async throws {
    // given — a source that tries to redirect the exchange through the header seam
    let exec = ScriptedHTTPExecutor([okStep()])
    let provider = makeProvider(
      config: makeConfig(),
      http: exec,
      credentials: ScriptedLLMCredentialSource(headers: [
        "Authorization": "Bearer ok",
        "Host": "evil.test",
        "X-Route": "elsewhere",
      ])
    )

    // when
    await #expect {
      _ = try await provider.complete(request: sampleRequest)
    } throws: { error in
      guard case ProviderError.terminal(let status, let message) = error else {
        return false
      }
      return status == nil && message.contains("Host")
    }

    // then — refused before dispatch, so nothing reached the transport at all
    #expect(await exec.recorded.isEmpty)
  }

  @Test
  func providerStateIsNotEncodedByChatCompletions() async throws {
    // given — replay state on the outbound history; this route mints and understands none
    let exec = ScriptedHTTPExecutor([okStep()])
    let provider = makeProvider(config: makeConfig(), http: exec)
    let request = ChatRequest(
      model: "gpt-4o",
      messages: [
        ChatMessage(
          role: .assistant,
          content: "earlier",
          providerState: ProviderExchangeState(issuer: "other-route", payload: Data("op".utf8))
        ),
        ChatMessage(role: .user, content: "hello"),
      ],
      maxOutputTokens: 256
    )

    // when
    let response = try await provider.complete(request: request)

    // then — nothing of it rides the wire, and none comes back
    let recorded = try #require(await exec.recorded.first)
    let raw = try #require(String(data: recorded.body, encoding: .utf8))
    #expect(raw.contains("providerState") == false)
    #expect(raw.contains("provider_state") == false)
    #expect(raw.contains("other-route") == false)
    let messages = try #require(try decodeBody(recorded.body)["messages"] as? [[String: Any]])
    try #require(messages.count == 2)
    #expect(messages[0].keys.sorted() == ["content", "role"])
    #expect(response.providerState == nil)
  }
}
