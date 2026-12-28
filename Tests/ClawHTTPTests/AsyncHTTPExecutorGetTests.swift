import AsyncHTTPClient
import ClawCore
import Foundation
import NIOHTTP1
import Testing

@testable import ClawHTTP

/// The `get` convenience, which is the one request path the fetch tool takes. The loopback harness
/// it shares with the other wire suites lives in `AsyncHTTPExecutorGeneralRequestTests`.
@Suite(.serialized)
struct AsyncHTTPExecutorGetTests {
  private func withNoRedirectExecutor<Result>(
    _ operation: (_ executor: AsyncHTTPExecutor) async throws -> Result
  ) async throws -> Result {
    var configuration = HTTPClient.Configuration()
    configuration.redirectConfiguration = .disallow
    return try await withExecutor(configuration: configuration, operation)
  }

  @Test(.timeLimit(.minutes(1)))
  func pageBeyondMaxBodyBytesFailsInsteadOfComingBackShort() async throws {
    // given
    try await withScriptedServer(routes: [
      "/big": ScriptedResponse(status: .ok, body: String(repeating: "a", count: 4096)),
    ]) { server in
      // when
      let failure = await #expect(throws: HTTPTransportFailure.self) {
        try await withNoRedirectExecutor { executor in
          try await executor.get(
            url: server.url("/big"),
            headers: [:],
            timeoutSeconds: 5,
            maxBodyBytes: 128
          )
        }
      }

      // then — this is what lets the fetch tool tell an over-cap page from a whole one and report
      // it; a truncated page returned as a success would reach the model with no signal at all
      #expect(failure?.disposition == .mayHaveBeenSent)
      #expect(failure?.safeMessage.contains("128") == true)
    }
  }
}
