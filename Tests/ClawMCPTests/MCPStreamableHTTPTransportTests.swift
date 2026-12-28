import ClawCore
import ClawTestSupport
import Foundation
import MCP
import Testing

@testable import ClawMCP

@Suite("MCP Streamable HTTP transport")
struct MCPStreamableHTTPTransportTests {
  @Test("a custom auth header carries the token verbatim")
  func customAuthHeader() async throws {
    // given
    let executor = ScriptedHTTPExecutor([.stream(TransportFixture.jsonHead(), [Fixture.reply])])
    let server = try TransportFixture.server(authHeader: "X-Api-Key")
    let transport = MCPStreamableHTTPTransport(server: server, token: "token-value", http: executor)
    try await transport.connect()

    // when
    try await transport.send(Fixture.request)

    // then
    #expect(await executor.lastHeaders["X-Api-Key"] == "token-value")
    #expect(await executor.lastHeaders["Authorization"] == nil)
  }

  @Test("the initialized notification already carries the negotiated protocol revision")
  func adoptsVersionBeforeInitializedNotification() async throws {
    // given a real SDK client and a server that selects an older supported revision
    let selected = "2025-06-18"
    let executor = ScriptedHTTPExecutor([
      .respondingStream { request in
        let envelope = try #require(
          JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
        )
        let identifier = try #require(envelope["id"])
        let response = try JSONSerialization.data(withJSONObject: [
          "jsonrpc": "2.0",
          "id": identifier,
          "result": [
            "protocolVersion": selected,
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "test", "version": "1"],
          ],
        ])
        return (TransportFixture.jsonHead(), [response])
      },
      .stream(HTTPStreamHead(statusCode: 202, headers: [:]), []),
    ])
    let transport = try TransportFixture.transport(http: executor)
    let client = Client(name: "test", version: "1")

    // when
    _ = try await client.connect(transport: transport)

    // then
    let requests = await executor.recorded
    let initialized = try #require(requests.last)
    let envelope = try #require(
      JSONSerialization.jsonObject(with: initialized.body) as? [String: Any]
    )
    #expect(envelope["method"] as? String == InitializedNotification.name)
    let versions = requests.map { request in
      request.headers[MCPHTTPHeader.protocolVersion]
    }
    #expect(versions == [MCPProtocol.version, selected])

    await client.disconnect()
  }

  @Test("the session id from the handshake is replayed on later requests")
  func sessionReplay() async throws {
    // given
    let executor = ScriptedHTTPExecutor([
      .stream(TransportFixture.jsonHead(session: "sess-1"), [Fixture.reply]),
      .stream(TransportFixture.jsonHead(), [Fixture.reply]),
    ])
    let transport = try TransportFixture.transport(http: executor)
    try await transport.connect()

    // when
    try await transport.send(Fixture.request)
    try await transport.send(Fixture.request)

    // then
    let recorded = await executor.recorded
    #expect(recorded.first?.headers["Mcp-Session-Id"] == nil)
    #expect(recorded.last?.headers["Mcp-Session-Id"] == "sess-1")
  }
}

// MARK: - Fixtures

private enum Fixture {
  static let request = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#.utf8)
  static let reply = Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8)
}

private enum TransportFixture {
  static func server(
    headers: [String: String] = [:],
    authHeader: String = MCPLimits.defaultAuthHeader,
    connectTimeoutSeconds: Int = MCPLimits.defaultConnectTimeoutSeconds,
    requestTimeoutSeconds: Int = MCPLimits.defaultRequestTimeoutSeconds
  ) throws -> MCPServerConfig {
    try MCPServerConfig(
      name: "linear",
      url: "https://mcp.example.com/mcp",
      headers: headers,
      authHeader: authHeader,
      connectTimeoutSeconds: connectTimeoutSeconds,
      requestTimeoutSeconds: requestTimeoutSeconds
    )
  }

  static func transport(
    http: any HTTPExecuting & HTTPStreaming
  ) throws -> MCPStreamableHTTPTransport {
    MCPStreamableHTTPTransport(server: try server(), http: http)
  }

  static func jsonHead(status: Int = 200, session: String? = nil) -> HTTPStreamHead {
    head(status: status, contentType: "application/json", session: session)
  }

  private static func head(status: Int, contentType: String, session: String?) -> HTTPStreamHead {
    var headers = ["Content-Type": contentType]
    if let session {
      headers["Mcp-Session-Id"] = session
    }
    return HTTPStreamHead(statusCode: status, headers: headers)
  }
}
