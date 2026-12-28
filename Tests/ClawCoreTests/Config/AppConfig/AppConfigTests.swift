import Foundation
import Testing

@testable import ClawCore

@Suite
struct AppConfigTests {
  private typealias EnvKey = AppConfig.EnvKey

  /// Adds the LLM keys every successful `load` now requires, unless the base already sets them.
  /// No secret keys here — the bot token / LLM key load via `SecretStore`, not `AppConfig`.
  private func envWithLLM(_ base: [String: String]) -> [String: String] {
    base.merging([EnvKey.llmBaseURL: "http://localhost:1234/v1", EnvKey.llmModel: "gpt-4o"]) {
      (existing, _) in
      existing
    }
  }

  @Test
  func malformedGroupChatsFailsClosed() {
    // given
    let env = envWithLLM([
      EnvKey.stateRoot: NSTemporaryDirectory(),
      EnvKey.groupChats: "-1001234567890, notachatid",
    ])

    // then
    #expect(throws: ConfigError.invalidGroupChats("notachatid")) {
      _ = try AppConfig.load(environment: env)
    }
  }

  @Test
  func staleBaseURLAndKeyAreIgnoredOnTheManagedRoute() throws {
    // given — a leftover base URL from a prior current-route install; the managed route must not read
    // it into its egress
    let env = chatGPTEnv([EnvKey.llmBaseURL: "https://leftover.example/v1"])

    // when
    let config = try AppConfig.load(environment: env)

    // then — the egress stays the fixed managed endpoint, never the stale configured one
    #expect(
      config.llm.route.descriptor.egress
        == .managed(
          providerID: .openAIChatGPT,
          endpoint: LLMProviderDescriptor.chatGPTResponsesEndpoint
        )
    )
  }

  @Test(arguments: [(allowlist: "", count: 0), (allowlist: "1,2", count: 2)])
  func heartbeatEnabledWithoutOneOwnerFailsClosed(_ fixture: (allowlist: String, count: Int)) {
    // given — the heartbeat's delivery target is the config-resolved owner DM (spec §12)
    var env = envWithLLM([EnvKey.stateRoot: NSTemporaryDirectory()])
    env[EnvKey.heartbeatEnabled] = "true"
    env[EnvKey.allowlist] = fixture.allowlist

    // when / then
    #expect(throws: ConfigError.heartbeatOwnerUnresolved(allowlistCount: fixture.count)) {
      try AppConfig.load(environment: env)
    }
  }

  @Test(arguments: [
    ("junk", "junk"),  // not CIDR notation
    ("198.18.0.84", "198.18.0.84"),  // bare address without a prefix
    ("198.18.0.0/33", "198.18.0.0/33"),  // prefix out of bounds
    ("198.18.0.0/15, junk", "junk"),  // one bad entry poisons the list
  ])
  func malformedWebFetchExemptCIDRsFailClosed(rawValue: String, badEntry: String) {
    // given
    var env = envWithLLM([EnvKey.stateRoot: NSTemporaryDirectory()])
    env[EnvKey.webFetchExemptCIDRs] = rawValue

    // when / then — a widening of the SSRF posture must never load half-parsed, and the error
    // names the offending entry rather than the whole list
    #expect(throws: ConfigError.invalidWebFetchExemptCIDR(badEntry)) {
      try AppConfig.load(environment: env)
    }
  }

  @Test(
    arguments: [
      "chainguard/python@sha256:" + String(repeating: "a", count: 64),
      "https://cgr.dev/chainguard/python@sha256:" + String(repeating: "a", count: 64),
      "cgr.dev/chainguard/python:latest",
      "cgr.dev/chainguard/python@sha256:" + String(repeating: "A", count: 64),
      "localhost/python@sha256:" + String(repeating: "a", count: 64),
      "127.0.0.1/python@sha256:" + String(repeating: "a", count: 64),
      "éxample.com/python@sha256:" + String(repeating: "a", count: 64),
      "cgr.dev/pythön@sha256:" + String(repeating: "a", count: 64),
      "cgr.dev:+443/python@sha256:" + String(repeating: "a", count: 64),
      "cgr.dev/python@sha256:abc",
      " cgr.dev/python@sha256:" + String(repeating: "a", count: 64),
    ] as [String]
  )
  func pinnedImageParserRejectsAmbiguousOrUntrustedReferences(_ rawValue: String) {
    // given / when / then
    #expect(PinnedImageReference.parse(rawValue) == nil)
  }

  @Test
  func enabledExecRejectsAnImageOutsideTheRegistryAllowlist() {
    // given
    let rawImage = "registry.example.com/team/python@sha256:" + String(repeating: "c", count: 64)
    var env = envWithLLM([EnvKey.stateRoot: NSTemporaryDirectory()])
    env[EnvKey.execEnabled] = "true"
    env[EnvKey.execImage] = rawImage
    env[EnvKey.execCPUs] = "1"

    // when / then
    #expect(throws: ConfigError.execImageRegistryNotAllowed("registry.example.com")) {
      try AppConfig.load(environment: env)
    }
  }

  @Test(arguments: ["", "localhost", "127.0.0.1", "bad host"])
  func invalidOrEmptyRegistryAllowlistFailsClosed(_ rawValue: String) {
    // given
    var env = envWithLLM([EnvKey.stateRoot: NSTemporaryDirectory()])
    env[EnvKey.execImageRegistries] = rawValue

    // when / then
    #expect(throws: ConfigError.invalidExecImageRegistry(rawValue)) {
      try AppConfig.load(environment: env)
    }
  }
}
