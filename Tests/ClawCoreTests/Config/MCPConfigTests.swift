import Foundation
import Testing

@testable import ClawCore

@Suite
struct MCPConfigTests {
  @Test
  func duplicateSanitizedNamesAreRejectedAcrossTheCatalog() throws {
    // given
    let servers = [
      try MCPServerConfig(name: "my docs", url: "https://example.com/a"),
      try MCPServerConfig(name: "my.docs", url: "https://example.com/b"),
    ]

    // when / then
    #expect(throws: MCPConfigError.duplicateServerName("my_docs")) {
      try MCPConfig(servers: servers)
    }
  }

  @Test(arguments: [
    "Bad Header",
    "Bad:Header",
    "Mcp-Session-Id",
    "content-type",
    "MCP-PROTOCOL-VERSION",
    "Host",
    "content-length",
    "Transfer-Encoding",
  ])
  func invalidOrReservedStaticHeadersAreRejected(_ header: String) {
    // given / when / then
    #expect(throws: MCPConfigError.self) {
      try MCPServerConfig(name: "docs", url: "https://example.com/mcp", headers: [header: "value"])
    }
  }

  @Test(arguments: ["Ünicode", "accept", "Mcp-Session-Id", "Host", "Content-Length"])
  func invalidOrReservedAuthHeadersAreRejected(_ header: String) {
    // given / when / then
    #expect(throws: MCPConfigError.self) {
      try MCPServerConfig(name: "docs", url: "https://example.com/mcp", authHeader: header)
    }
  }

  @Test(arguments: ["line\rbreak", "line\nbreak", "control\u{0085}break"])
  func staticHeaderValuesCannotInjectControls(_ value: String) {
    // given / when / then
    #expect(throws: MCPConfigError.self) {
      try MCPServerConfig(
        name: "docs",
        url: "https://example.com/mcp",
        headers: ["X-Client": value]
      )
    }
  }
}
