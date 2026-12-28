import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawLLM

/// The assembled ChatGPT Responses provider: one fixed endpoint, one allowlisted header set, and one
/// attempt engine that both `complete` and `stream` drive. Every HTTP outcome is scripted at the
/// unmanaged seam and every delay runs on a manual clock, so nothing here waits on real time.
@Suite
struct ChatGPTResponsesProviderTests {
  @Test(.timeLimit(.minutes(1)))
  func twoCasingsOfAuthorizationAreRejectedBeforeHTTPRatherThanSilentlyMerged() async throws {
    // given — a source handing back both spellings of Authorization carrying different bearers, which
    // the allowlist maps to one canonical key
    let credentials = ScriptedLLMCredentialSource(
      headers: ["Authorization": "Bearer canonical", "authorization": "Bearer shadow"],
      redactionValues: ["canonical", "shadow"]
    )
    let harness = ProviderHarness(
      steps: [.stream(okHead, Fixtures.basicSuccess())],
      credentials: credentials
    )

    // when
    let failure = await requireProviderFailure {
      try await harness.provider.complete(request: plainRequest)
    }

    // then — the collision is refused before any dispatch, so sort order never gets to pick the bearer
    #expect(await harness.http.recorded.isEmpty)
    #expect(failure.accounting == .notStarted)
    guard case .terminal(_, let message) = failure.cause else {
      Issue.record("expected a terminal refusal, got \(failure.cause)")
      return
    }
    #expect(message.contains("more than once"))
  }
}

// MARK: - Shared support

private typealias Support = ChatGPTProviderTestSupport
private typealias ProviderHarness = Support.Harness
private typealias Fixtures = Support.Fixtures
private let okHead = Support.okHead
private let plainRequest = Support.plainRequest

// MARK: - Assertions

private func requireProviderFailure(_ body: () async throws -> some Any) async -> ProviderFailure {
  do {
    _ = try await body()
    Issue.record("expected the call to throw a ProviderFailure")
    return ProviderFailure(
      cause: .terminal(status: nil, message: "unreached"),
      accounting: .notStarted
    )
  } catch let failure as ProviderFailure {
    return failure
  } catch {
    Issue.record("expected a ProviderFailure, got \(error)")
    return ProviderFailure(
      cause: .terminal(status: nil, message: "unreached"),
      accounting: .notStarted
    )
  }
}
