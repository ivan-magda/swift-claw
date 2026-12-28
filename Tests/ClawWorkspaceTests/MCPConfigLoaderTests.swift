import ClawCore
import Foundation
import Testing

@testable import ClawWorkspace

private let unknownToolsKeyYAML =
  "servers:\n  - name: docs\n    url: https://example.com/mcp\n    tools:\n      only: []\n"

@Suite
struct MCPConfigLoaderTests {
  @Test
  func explicitEmptyIncludeExposesNoRemoteTools() throws {
    // given
    let yaml = """
      servers:
        - name: docs
          url: https://example.com/mcp
          tools:
            include: []
      """

    // when
    let server = try #require(MCPConfigLoader.parse(yaml: yaml).servers.first)

    // then
    #expect(server.tools.include == [])
    #expect(server.tools.allows("search") == false)
  }

  @Test(arguments: [
    (
      "unknown top-level key",
      yaml: "server:\n  - name: docs\n",
      expected: MCPConfigError.unknownKey("server")
    ),
    (
      "unknown server key",
      yaml: "servers:\n  - name: docs\n    url: https://example.com/mcp\n    timeout: 5\n",
      expected: MCPConfigError.unknownKey("servers[0].timeout")
    ),
    (
      "unknown tools key",
      yaml: unknownToolsKeyYAML,
      expected: MCPConfigError.unknownKey("servers[0].tools.only")
    ),
    (
      "missing url",
      yaml: "servers:\n  - name: docs\n",
      expected: MCPConfigError.missingValue(key: "servers[0].url")
    ),
    (
      "unparseable url",
      yaml: "servers:\n  - name: docs\n    url: \"not a url\"\n",
      expected: MCPConfigError.invalidURL(server: "docs", value: "not a url")
    ),
    (
      "non-http scheme",
      yaml: "servers:\n  - name: docs\n    url: file:///etc/passwd\n",
      expected: MCPConfigError.unsupportedScheme(server: "docs", value: "file")
    ),
    (
      "duplicate name after sanitization",
      yaml: """
      servers:
        - name: my-docs
          url: https://example.com/a
        - name: my_docs
          url: https://example.com/b
      """,
      expected: MCPConfigError.duplicateServerName("my_docs")
    ),
    (
      "dangerous risk override",
      yaml: """
      servers:
        - name: docs
          url: https://example.com/mcp
          tools:
            risk:
              wipe: dangerous
      """,
      expected: MCPConfigError.dangerousRiskOverride(server: "docs", tool: "wipe")
    ),
    (
      "unknown risk tier",
      yaml: """
      servers:
        - name: docs
          url: https://example.com/mcp
          tools:
            risk:
              wipe: maybe
      """,
      expected: MCPConfigError.invalidValue(key: "servers[0].tools.risk.wipe", value: "maybe")
    ),
    (
      "out-of-range timeout",
      yaml: """
      servers:
        - name: docs
          url: https://example.com/mcp
          requestTimeoutSeconds: 0
      """,
      expected: MCPConfigError.invalidValue(key: "requestTimeoutSeconds", value: "0")
    ),
    (
      "auth header shadowed by a static header",
      yaml: """
      servers:
        - name: docs
          url: https://example.com/mcp
          headers:
            authorization: Bearer pasted-token
      """,
      expected: MCPConfigError.invalidValue(key: "headers", value: "Authorization")
    ),
    (
      "server entry is not a mapping",
      yaml: "servers:\n  - docs\n",
      expected: MCPConfigError.invalidValue(key: "servers[0]", value: "expected a mapping")
    ),
    (
      "servers is not a list",
      yaml: "servers: docs\n",
      expected: MCPConfigError.invalidValue(key: "servers", value: "expected a list")
    ),
  ])
  func rejectsInvalidConfig(description: String, yaml: String, expected: MCPConfigError) {
    // given / when / then
    #expect(throws: expected) {
      try MCPConfigLoader.parse(yaml: yaml)
    }
  }
}
