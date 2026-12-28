import ClawCore
import ClawTestSupport
import Testing

@testable import ClawLLM

@Suite("Provider roster composition")
struct ProviderRosterFactoryTests {
  @Test("the fallback bearer never reaches the primary route")
  func bearersAreRouteScoped() async throws {
    // given — two static-bearer routes, so each request's Authorization header names the loader its
    // route was composed with
    let primary = makeCurrentRoute(endpoint: "https://primary.example/v1")
    let fallback = makeCurrentRoute(endpoint: "https://fallback.example/v1")
    let http = ScriptedHTTPExecutor([okStep(), okStep()])
    let stack = try ProviderStackFactory.makeRoster(
      primaryRoute: primary,
      fallbackRoute: fallback,
      settings: settings(route: primary),
      loadStaticBearer: {
        "primary-key"
      },
      loadFallbackBearer: {
        "fallback-key"
      },
      makeManagedCredentialStore: {
        ScriptedCredentialStore(.value(nil))
      },
      http: http,
      buildVersion: "test"
    )

    // when
    _ = try await stack.roster.primary.provider.complete(request: sampleRequest)
    _ = try await #require(stack.roster.fallback).provider.complete(request: sampleRequest)

    // then
    let recorded = await http.recorded
    try #require(recorded.count == 2)
    #expect(recorded[0].url.hasPrefix("https://primary.example/v1"))
    #expect(recorded[0].headers["Authorization"] == "Bearer primary-key")
    #expect(recorded[1].url.hasPrefix("https://fallback.example/v1"))
    #expect(recorded[1].headers["Authorization"] == "Bearer fallback-key")
  }
}
