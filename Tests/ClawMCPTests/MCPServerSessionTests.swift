import ClawCore
import Foundation
import MCP
import Testing

@testable import ClawMCP

@Suite("MCP server session")
struct MCPServerSessionTests {
  @Test("a server that repeats a cursor is refused")
  func repeatedCursor() async throws {
    // given
    let scripted = ScriptedMCPServer(list: { _ in
      ListTools.Result(tools: [ScriptedMCPServer.tool("looping")], nextCursor: "same")
    })
    let session = try SessionFixture.session(against: scripted)

    // when / then
    await #expect(throws: MCPSessionError.pagingStalled) {
      try await session.listAllTools()
    }
    await SessionFixture.tearDown(session, scripted)
  }

  @Test("a call that finds the session expired reconnects once and retries")
  func reconnectsOnExpiredSession() async throws {
    // given the first connection drops our session on the call that follows its handshake
    let scripted = ScriptedMCPServer(list: ScriptedMCPServer.paged([[]]))
    let session = try SessionFixture.session(against: scripted) { transport, connection in
      guard connection == 1 else {
        return transport
      }
      return FaultyTransport(
        wrapping: transport,
        failingSend: FaultyTransport.firstCallSend,
        with: MCPTransportError.sessionExpired
      )
    }
    try await session.connect()

    // when
    let result = try await session.callTool(name: "list_issues", arguments: [:])

    // then the retry landed on a second connection
    #expect(await scripted.connections == 2)
    #expect(
      result.content == [.text(text: "list_issues on connection 2", annotations: nil, _meta: nil)]
    )
    await SessionFixture.tearDown(session, scripted)
  }

  @Test("a failure that may have executed is never retried")
  func doesNotRetryPossiblyExecutedCall() async throws {
    // given
    let scripted = ScriptedMCPServer(list: ScriptedMCPServer.paged([[]]))
    let session = try SessionFixture.session(against: scripted) { transport, connection in
      guard connection == 1 else {
        return transport
      }
      return FaultyTransport(
        wrapping: transport,
        failingSend: FaultyTransport.firstCallSend,
        with: MCPTransportError.httpStatus(500)
      )
    }
    try await session.connect()

    // when / then
    await #expect(throws: MCPTransportError.httpStatus(500)) {
      try await session.callTool(name: "create_issue", arguments: [:])
    }
    #expect(await scripted.connections == 1)
    await SessionFixture.tearDown(session, scripted)
  }

  @Test("a call that provably never left is retried; one that may have run is not")
  func retriesOnlyWhatNeverReachedTheTool() async throws {
    // given the same mid-call failure, differing only in whether it could have executed
    let cases: [(HTTPTransmissionDisposition, Int)] = [
      (.definitelyNotSent, 2),
      (.mayHaveBeenSent, 1),
    ]

    for (disposition, expectedConnections) in cases {
      let scripted = ScriptedMCPServer(list: ScriptedMCPServer.paged([[]]))
      let failure = MCPTransportError.requestFailed(
        HTTPTransportFailure(disposition: disposition, safeMessage: "call interrupted")
      )
      let session = try SessionFixture.session(against: scripted) { transport, connection in
        guard connection == 1 else {
          return transport
        }
        return FaultyTransport(
          wrapping: transport,
          failingSend: FaultyTransport.firstCallSend,
          with: failure
        )
      }
      try await session.connect()

      // when
      let result = try? await session.callTool(name: "create_issue", arguments: [:])

      // then a second side effect is never risked for the sake of one more attempt
      #expect(await scripted.connections == expectedConnections)
      #expect((result == nil) == (disposition == .mayHaveBeenSent))
      await SessionFixture.tearDown(session, scripted)
    }
  }
}

private enum SessionFixture {
  static let clientVersion = "0.0.0-test"

  static func config(
    name: String = "linear",
    tools: MCPToolFilter = .allowAll
  ) throws -> MCPServerConfig {
    try MCPServerConfig(name: name, url: "https://mcp.example.com/mcp", tools: tools)
  }

  /// A session whose every connection is served by `scripted`, optionally wrapped per connection.
  static func session(
    against scripted: ScriptedMCPServer,
    config: MCPServerConfig? = nil,
    transport: (
      @Sendable (_ transport: InMemoryTransport, _ connectionCount: Int) async -> any Transport
    )? = nil
  ) throws -> MCPServerSession {
    MCPServerSession(
      config: try config ?? SessionFixture.config(),
      transportFactory: StubTransportFactory {
        let opened = try await scripted.makeTransport()
        guard let transport else {
          return opened
        }
        return await transport(opened, await scripted.connections)
      },
      clientVersion: clientVersion
    )
  }

  static func tearDown(_ session: MCPServerSession, _ scripted: ScriptedMCPServer) async {
    await session.disconnect()
    await scripted.stop()
  }
}
