import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawTools

/// Scripted probe: always answers with the canned detection.
struct ScriptedFakeIPDetector: FakeIPDetecting {
  let detection: FakeIPDetection

  func detect() async -> FakeIPDetection {
    detection
  }
}

@Suite
struct WebFetchToolTests {
  private let publicAddress: ResolvedAddress
  private let privateAddress: ResolvedAddress

  init() throws {
    publicAddress = try #require(ResolvedAddress.parse("93.184.216.34"))
    privateAddress = try #require(ResolvedAddress.parse("10.0.0.5"))
  }

  private func htmlResult(_ body: String, status: Int = 200) -> HTTPResult {
    HTTPResult(
      statusCode: status,
      headers: ["Content-Type": "text/html; charset=utf-8"],
      body: Data(body.utf8)
    )
  }

  private func makeTool(
    http: RecordingHTTPExecutor,
    resolver: ScriptedResolver,
    exemptCIDRs: [CIDR] = [],
    fakeIPDetector: (any FakeIPDetecting)? = nil
  ) -> WebFetchTool {
    WebFetchTool(
      http: http,
      resolver: resolver,
      redactor: SecretRedactor(secretValues: ["tok-secret-1"]),
      exemptCIDRs: exemptCIDRs,
      fakeIPDetector: fakeIPDetector
    )
  }

  /// The gate resolves the canonical URL and hands it to `execute`; these tests stand in for the
  /// gate by canonicalizing the raw URL the same way before dispatch.
  private func fetch(_ tool: WebFetchTool, url: String) async -> ToolPayload {
    let canonicalTarget: String
    switch CanonicalURL.canonicalize(url) {
    case .success(let canonical):
      canonicalTarget = canonical
    case .failure:
      canonicalTarget = url
    }
    return await tool.execute(
      arguments: .object(["url": .string(url)]),
      canonicalTarget: canonicalTarget
    )
  }

  @Test
  func mixedResolutionIsBlocked() async throws {
    // given — EVERY returned address must be public (§7.2)
    let http = RecordingHTTPExecutor(responses: [:])
    let tool = makeTool(
      http: http,
      resolver: ScriptedResolver(table: ["dual.example": [publicAddress, privateAddress]])
    )

    // when / then
    #expect((await fetch(tool, url: "https://dual.example/")).status == .blockedSSRF)
  }

  @Test
  func emptyResolutionIsBlockedBeforeAnyRequest() async throws {
    // given — a resolver that returns ZERO addresses must NOT vacuously pass the SSRF check
    let http = RecordingHTTPExecutor(responses: [:])
    let tool = makeTool(http: http, resolver: ScriptedResolver(table: ["empty.example": []]))

    // when
    let payload = await fetch(tool, url: "https://empty.example/")

    // then — refused as SSRF, and the stub saw NOTHING
    #expect(payload.status == .blockedSSRF)
    #expect(await http.requestedURLs.isEmpty)
  }

  @Test
  func redirectIntoPrivateRangeIsBlockedMidChain() async throws {
    // given — public host 301s to a private-resolving host (the blocklist re-runs per hop)
    let http = RecordingHTTPExecutor(responses: [
      "https://example.com/start": HTTPResult(
        statusCode: 301,
        headers: ["Location": "https://internal.example/steal"],
        body: Data()
      ),
    ])
    let tool = makeTool(
      http: http,
      resolver: ScriptedResolver(table: [
        "example.com": [publicAddress],
        "internal.example": [privateAddress],
      ])
    )

    // when
    let payload = await fetch(tool, url: "https://example.com/start")

    // then — hop 1 requested, hop 2 refused before any request
    #expect(payload.status == .blockedSSRF)
    #expect(await http.requestedURLs == ["https://example.com/start"])
  }

  @Test
  func privateResolutionStaysBlockedEvenWithFakeIPConfirmed() async throws {
    // given — the relaxation is scoped to the benchmarking row: RFC-1918 (and loopback/metadata)
    // must stay refused no matter what the probe says
    let fakeIPSample = try #require(ResolvedAddress.parse("198.18.0.84"))
    let http = RecordingHTTPExecutor(responses: [:])
    let tool = makeTool(
      http: http,
      resolver: ScriptedResolver(table: ["internal.example": [privateAddress]]),
      fakeIPDetector: ScriptedFakeIPDetector(detection: .active(sample: fakeIPSample))
    )

    // when / then
    #expect((await fetch(tool, url: "https://internal.example/")).status == .blockedSSRF)
    #expect(await http.requestedURLs.isEmpty)
  }

  @Test
  func exemptCIDRAllowsMatchingResolutionWithoutProbeConfirmation() async throws {
    // given — the owner exempted a fake IPv6 pool; the probe confirms nothing
    let fakeV6Address = try #require(ResolvedAddress.parse("fc00::1234"))
    let exemptBlock = try #require(CIDR.parse("fc00::/18"))
    let http = RecordingHTTPExecutor(responses: [
      "https://blog.example/post": htmlResult("<html><body><p>via the tunnel</p></body></html>"),
    ])
    let tool = makeTool(
      http: http,
      resolver: ScriptedResolver(table: ["blog.example": [fakeV6Address]]),
      exemptCIDRs: [exemptBlock],
      fakeIPDetector: ScriptedFakeIPDetector(detection: .inactive)
    )

    // when
    let payload = await fetch(tool, url: "https://blog.example/post")

    // then — the manual override alone opts the block in
    #expect(payload.status == .ok)
    #expect(payload.content.contains("via the tunnel"))
  }

  @Test
  func exemptCIDRDoesNotCoverOtherBlockedRanges() async throws {
    // given — an exemption for the v6 pool must not leak onto RFC-1918
    let exemptBlock = try #require(CIDR.parse("fc00::/18"))
    let http = RecordingHTTPExecutor(responses: [:])
    let tool = makeTool(
      http: http,
      resolver: ScriptedResolver(table: ["internal.example": [privateAddress]]),
      exemptCIDRs: [exemptBlock],
      fakeIPDetector: ScriptedFakeIPDetector(detection: .inactive)
    )

    // when / then
    #expect((await fetch(tool, url: "https://internal.example/")).status == .blockedSSRF)
    #expect(await http.requestedURLs.isEmpty)
  }

  @Test
  func literalBenchmarkAddressStaysRefusedEvenWithBothWideningsAvailable() async throws {
    // given — a literal-IP URL inside the pool, with the probe confirming fake-IP mode AND an
    // exempt CIDR covering the block: the widenings apply to resolved hostnames only (a fake-IP
    // resolver never rewrites a literal, and pool addresses recycle, so a literal target is
    // meaningless there)
    let fakeIPAddress = try #require(ResolvedAddress.parse("198.18.0.84"))
    let poolBlock = try #require(CIDR.parse("198.18.0.0/15"))
    let http = RecordingHTTPExecutor(responses: [:])
    let tool = makeTool(
      http: http,
      resolver: ScriptedResolver(table: [:]),
      exemptCIDRs: [poolBlock],
      fakeIPDetector: ScriptedFakeIPDetector(detection: .active(sample: fakeIPAddress))
    )

    // when
    let payload = await fetch(tool, url: "https://198.18.0.84/page")

    // then — refused although BOTH widenings would cover a hostname resolving to this address
    #expect(payload.status == .blockedSSRF)
    #expect(await http.requestedURLs.isEmpty)
  }

  @Test
  func legacyNumericLiteralStaysRefusedEvenWhenFakeIPConfirmed() async throws {
    // given — the integer spelling of 198.18.0.84 (http://3323068500/); strict inet_pton rejects
    // it but getaddrinfo resolves it into the pool. It must still count as a literal (pure
    // blocklist), not ride either widening, even with the probe active AND the pool exempted
    let fakeIPAddress = try #require(ResolvedAddress.parse("198.18.0.84"))
    let poolBlock = try #require(CIDR.parse("198.18.0.0/15"))
    let http = RecordingHTTPExecutor(responses: [:])
    let tool = makeTool(
      http: http,
      resolver: ScriptedResolver(table: ["3323068500": [fakeIPAddress]]),
      exemptCIDRs: [poolBlock],
      fakeIPDetector: ScriptedFakeIPDetector(detection: .active(sample: fakeIPAddress))
    )

    // when
    let payload = await fetch(tool, url: "http://3323068500/page")

    // then
    #expect(payload.status == .blockedSSRF)
    #expect(await http.requestedURLs.isEmpty)
  }
}
