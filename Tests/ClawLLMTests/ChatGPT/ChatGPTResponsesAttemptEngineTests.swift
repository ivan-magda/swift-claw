import ClawAuth
import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawLLM

/// The shared Responses attempt engine: one exposure reducer, one wire-attempt budget across every
/// retry class, and no retry after a successful SSE response head. Every HTTP outcome is
/// scripted at the unmanaged seam and every delay runs on a manual clock, so nothing here waits on
/// real time.
@Suite
struct ChatGPTResponsesAttemptEngineTests {
  // MARK: - 401 sequence

  @Test(.timeLimit(.minutes(1)))
  func aClean401RefreshesWithTheRequestGenerationThenRetriesOnce() async throws {
    // given — the first attempt's head is a clean 401, the retry succeeds
    let harness = Harness(steps: [
      .stream(Support.head(401), Fixtures.errorBody("expired")),
      .stream(okHead, Fixtures.basicSuccess()),
    ])

    // when
    let outcome = await harness.run()

    // then — one refresh rejection carrying the first request's generation, then a second attempt
    #expect(await harness.attemptCount == 2)
    let rejections = await harness.credentialRejections
    #expect(
      rejections == [
        GenerationRecordingCredentialSource.Rejection(
          generation: LLMCredentialGeneration(value: 1),
          disposition: .refresh
        ),
      ]
    )
    _ = try requireCompleted(outcome)
  }

  @Test(.timeLimit(.minutes(1)))
  func aRejectedTokenMarkerFailureCannotBecomeAReplacementThatReusesTheToken() async throws {
    // given — neither the reject path nor its one publication retry can persist the expired marker
    let store = RecordingLLMCredentialStore(failing: .publicationFailed)
    let oauth = ScriptedChatGPTOAuthRefresh([.success(refreshedCredentialPair())])
    let credentials = makeManagedCredentialSource(store: store, oauth: oauth)
    let harness = Harness(
      steps: [.stream(Support.head(401), Fixtures.errorBody("expired"))],
      retryBudget: 1,
      credentialSource: credentials
    )

    // when
    let outcome = await harness.run()

    // then — no OAuth or second inference starts, and the distinct non-replaceable cause prevents a
    // new worker from loading the still-fresh rejected credential left on disk
    #expect(await harness.attemptCount == 1)
    #expect(await oauth.callCount == 0)
    #expect(store.saveAttempts == 2)
    #expect(failureCause(outcome) == .credentialStateUnavailable)
    #expect(Support.accounting(of: outcome) == .notStarted)
  }

  @Test(.timeLimit(.minutes(1)))
  func aMayHaveBeenSentTransportFailureIsNotRetried() async throws {
    // given — an ambiguous send that a retry could double-charge
    let token = GenerationRecordingCredentialSource.accessToken
    let harness = Harness(steps: [
      .transportFailure(
        HTTPTransportFailure(disposition: .mayHaveBeenSent, safeMessage: "dropped \(token)")
      ),
      .stream(okHead, Fixtures.basicSuccess()),
    ])

    // when
    let outcome = await harness.run()

    // then — a single attempt, conservative accounting, and no second dispatch of the success step
    #expect(await harness.attemptCount == 1)
    #expect(await harness.delays.isEmpty)
    let failure = try #require(failureCause(outcome))
    #expect(failure == .transportFailure(message: "dropped \(SecretRedactor.replacement)"))
    #expect(Support.message(of: failure)?.contains(token) == false)
    #expect(Support.accounting(of: outcome) == .mayHaveStarted(observedCompletionTokens: 0))
  }

  @Test(.timeLimit(.minutes(1)))
  func strictTerminalValidationRejectsAConflictingAliasInALaterChunk() async throws {
    // given — the production default may finish on the first terminal, but an evaluation must drain
    // the stream and reconcile a later alias even when the transport delivers it separately.
    let body =
      Array(Fixtures.basicSuccess().dropLast()) + [
        Fixtures.completedTerminal(),
        Fixtures.event(
          #"""
          {"type":"response.done","response":{"id":"resp_1","status":"completed",\#
          "model":"gpt-5.6-sol"}}
          """#
        ),
        Fixtures.event(
          #"""
          {"type":"response.done","response":{"id":"resp_1","status":"completed",\#
          "model":"different-model"}}
          """#
        ),
      ]
    let harness = Harness(
      steps: [.stream(okHead, body)],
      terminalValidationPolicy: .throughStreamEnd
    )

    // when
    let outcome = await harness.run()

    // then — stopping at the first chunk would incorrectly return a completed response.
    #expect(await harness.attemptCount == 1)
    #expect(failureCause(outcome) == .modelIdentityMismatch)
  }

  // MARK: - The retry boundary

  @Test(.timeLimit(.minutes(1)))
  func aFailureAfterTheFirstDataByteIsNeverReplayed() async throws {
    // given — a 2xx stream that emits a data event and then drops the connection
    let token = GenerationRecordingCredentialSource.accessToken
    let harness = Harness(steps: [
      .streamFailure(
        okHead,
        Fixtures.slowSuccess(),
        ScriptedTransportFailure(message: "dropped mid-stream \(token)")
      ),
      .stream(okHead, Fixtures.basicSuccess()),
    ])

    // when
    let outcome = await harness.run()

    // then — the successful head made stream failures terminal, so the drop is not retried, and the
    // generated deltas are carried as a conservative lower bound
    #expect(await harness.attemptCount == 1)
    let failure = try #require(failureCause(outcome))
    #expect(
      failure == .transportFailure(message: "dropped mid-stream \(SecretRedactor.replacement)")
    )
    #expect(Support.message(of: failure)?.contains(token) == false)
    #expect(Support.isConservative(Support.accounting(of: outcome)))
  }

  @Test(.timeLimit(.minutes(1)))
  func aTerminalFreeStreamEOFIsConservativeAndNotRetried() async throws {
    // given — a 2xx stream that ends without ever stating an outcome
    let harness = Harness(steps: [
      .stream(okHead, Fixtures.slowSuccess()),
      .stream(okHead, Fixtures.basicSuccess()),
    ])

    // when
    let outcome = await harness.run()

    // then
    #expect(await harness.attemptCount == 1)
    #expect(failureCause(outcome) == .partialStreamWithoutCompletedTerminal)
    #expect(Support.isConservative(Support.accounting(of: outcome)))
  }
}

// MARK: - Assertions

private func requireCompleted(_ outcome: LLMStreamTermination) throws -> ChatResponse {
  guard case .completed(let response) = outcome else {
    Issue.record("expected a completed outcome, got \(outcome)")
    throw CancellationError()
  }
  return response
}

private func failureCause(_ outcome: LLMStreamTermination) -> ProviderError? {
  guard case .failed(let failure) = outcome else {
    return nil
  }
  return failure.cause
}

private func refreshedCredentialPair() -> ChatGPTTokenPair {
  ChatGPTTokenPair(
    accessToken: "rotated-access-token",
    refreshToken: "rotated-refresh-token",
    expiresAt: Date().addingTimeInterval(3_600)
  )
}

private func makeManagedCredentialSource(
  store: RecordingLLMCredentialStore,
  oauth: ScriptedChatGPTOAuthRefresh
) -> ChatGPTCredentialSource<ScriptedClock> {
  ChatGPTCredentialSource(
    initialCredential: storedCredential(),
    store: store,
    oauth: oauth,
    clock: ScriptedClock { _ in },
    wallDate: Date.init
  )
}

// MARK: - Harness

/// Wires the engine to a scripted transport, a recording credential source, and a manual clock, so a
/// test states an HTTP script and reads back attempt counts, credential rejections, honored delays,
/// and emitted deltas.
private struct Harness: Sendable {
  let normalIdentity: ChatGPTReplayIdentity

  private let recordingCredentials: GenerationRecordingCredentialSource?
  private let engine: ChatGPTResponsesAttemptEngine
  private let http: ScriptedHTTPExecutor
  private let sleeps: SleepRecorder
  private let plan: ChatGPTResponsesAttemptPlan

  init(
    steps: [ScriptedHTTPExecutor.Step],
    retryBudget: Int = 3,
    requestTimeoutSeconds: Int = 30,
    treatsQuotaAsTerminal: Bool = false,
    terminalValidationPolicy: StreamingTerminalValidationPolicy = .firstTerminal,
    progressExplanationsEnabled: Bool = false,
    credentialSource: (any LLMCredentialSource)? = nil
  ) {
    let profileID = Support.fixedUUID("00000000-0000-0000-0000-0000000000AA")
    let wireModel = "gpt-5"
    let normalEpoch = Support.fixedUUID("11111111-1111-1111-1111-111111111111")
    let recoveryEpoch = Support.fixedUUID("22222222-2222-2222-2222-222222222222")

    let codec = ChatGPTProviderStateCodec {
      recoveryEpoch
    }
    self.normalIdentity = ChatGPTReplayIdentity(
      profileID: profileID,
      wireModel: wireModel,
      epoch: normalEpoch
    )
    let resolvedCredentials: any LLMCredentialSource
    if let credentialSource {
      recordingCredentials = nil
      resolvedCredentials = credentialSource
    } else {
      let credentials = GenerationRecordingCredentialSource()
      recordingCredentials = credentials
      resolvedCredentials = credentials
    }
    let http = ScriptedHTTPExecutor(steps)
    self.http = http
    let sleeps = SleepRecorder()
    self.sleeps = sleeps

    self.plan = ChatGPTResponsesAttemptPlan(
      codec: codec,
      identity: normalIdentity,
      profileID: profileID,
      wireModel: wireModel,
      outputScope: nil,
      terminalValidationPolicy: terminalValidationPolicy,
      progressExplanationsEnabled: progressExplanationsEnabled
    ) { authorization, _, beginHandoff in
      return HTTPRequest(
        method: .post,
        url: "https://chatgpt.test/responses",
        headers: authorization.headers,
        body: Data("{}".utf8),
        timeout: .seconds(requestTimeoutSeconds),
        responseBodyPolicy: .streaming(
          maximumUnreadBytes: HTTPResponseBodyPolicy.maximumUnreadStreamBytes,
          errorBytes: HTTPResponseBodyPolicy.diagnosticBodyBytes
        ),
        beginHandoff: beginHandoff
      )
    }

    let clock = ScriptedClock { delay in
      await sleeps.record(delay / .seconds(1))
    }
    self.engine = ChatGPTResponsesAttemptEngine(
      credentials: resolvedCredentials,
      http: http,
      clock: clock,
      jitter: {
        $0
      },
      retryBudget: retryBudget,
      requestTimeoutSeconds: requestTimeoutSeconds,
      treatsQuotaAsTerminal: treatsQuotaAsTerminal
    )
  }

  func run() async -> LLMStreamTermination {
    await engine.run(plan: plan) { _ in }
  }

  var attemptCount: Int {
    get async {
      await http.recorded.count
    }
  }

  var delays: [Double] {
    get async {
      await sleeps.delays
    }
  }

  var credentialRejections: [GenerationRecordingCredentialSource.Rejection] {
    get async {
      guard let recordingCredentials else {
        return []
      }
      return await recordingCredentials.rejections
    }
  }
}

// MARK: - Test doubles

/// Records the credential-generation rejections the engine issues, and rotates the live generation on
/// a refresh the way a refreshable source does, so a stale-generation reject cannot rotate twice.
private actor GenerationRecordingCredentialSource: LLMCredentialSource {
  static let accessToken = "secret-token"

  struct Rejection: Sendable, Equatable {
    let generation: LLMCredentialGeneration
    let disposition: LLMCredentialRejection
  }

  private var generationValue: UInt64 = 1
  private(set) var rejections: [Rejection] = []

  func authorization() async throws -> LLMRequestAuthorization {
    LLMRequestAuthorization(
      headers: ["Authorization": "Bearer \(Self.accessToken)"],
      redactionValues: [Self.accessToken],
      generation: LLMCredentialGeneration(value: generationValue)
    )
  }

  func reject(generation: LLMCredentialGeneration, disposition: LLMCredentialRejection) async {
    rejections.append(Rejection(generation: generation, disposition: disposition))
    if disposition == .refresh, generation.value == generationValue {
      generationValue += 1
    }
  }

  func shutdown() async throws {}
}

// MARK: - Shared support

private typealias Support = ChatGPTProviderTestSupport
private typealias Fixtures = Support.Fixtures

private let okHead = Support.okHead
