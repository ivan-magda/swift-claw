import ClawCore
import ClawSecrets
import ClawTestSupport
import Foundation
import Testing

@testable import clawd

/// The redaction union the whole process inherits, built before the first logger exists.
@Suite
struct MCPBootInputsTests {
  @Test("a token bound to a different URL is redacted but never sent")
  func rePointedTokenIsTreatedAsAbsent() throws {
    // given
    let inputs = MCPBootInputs(
      config: try MCPConfig(servers: [try server(named: "linear")]),
      credentials: ["linear": .boundToDifferentURL],
      credentialRedactionValues: ["old-host-token"]
    )

    // when
    let values = inputs.redactionValues(
      with: Secrets(telegramBotToken: "tg-token", llmAPIKey: nil, searchAPIKey: nil)
    )

    // then
    #expect(values == ["tg-token", "old-host-token"])
    #expect(inputs.token(for: "linear") == nil)
  }

  @Test("the run command hands every loaded secret to the logging bootstrap")
  func runCommandBootstrapsLoggingWithTheCompleteRedactionSet() throws {
    // given
    let inputs = MCPBootInputs(
      config: try MCPConfig(servers: [try server(named: "linear")]),
      credentials: ["linear": .token("mcp-linear-secret-token")],
      credentialRedactionValues: ["mcp-linear-secret-token"]
    )
    let secrets = Secrets(
      telegramBotToken: "tg-token",
      llmAPIKey: "llm-secret-token",
      searchAPIKey: "search-secret-token"
    )
    let capture = BootLoggingCapture()

    // when
    let logging = RunCommand.makeBootLogging(secrets: secrets, mcp: inputs) { values in
      capture.record(values)
      return TestLog.silent
    }

    // then
    let expected = Set([
      "tg-token",
      "llm-secret-token",
      "search-secret-token",
      "mcp-linear-secret-token",
    ])
    #expect(Set(capture.values) == expected)
    #expect(Set(logging.redactionValues) == expected)
  }

  private func server(named name: String) throws -> MCPServerConfig {
    try MCPServerConfig(name: name, url: "https://\(name).test.invalid/mcp")
  }
}

private final class BootLoggingCapture: @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []

  var values: [String] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }

  func record(_ values: [String]) {
    lock.lock()
    defer { lock.unlock() }
    recorded = values
  }
}
