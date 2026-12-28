import ClawCore
import Foundation
import MCP
import Testing

@testable import ClawMCP

@Suite("MCP catalog resolver")
struct MCPCatalogResolverTests {
  @Test(arguments: [
    MCPToolFilter(exclude: ["drop"]),
    MCPToolFilter(include: ["keep"], exclude: ["keep"]),
  ])
  func excludeFilters(filter: MCPToolFilter) async throws {
    // given a server advertising more tools than the owner permits
    let server = ScriptedMCPServer(
      list: ScriptedMCPServer.paged([
        [ScriptedMCPServer.tool("keep"), ScriptedMCPServer.tool("drop")],
      ])
    )
    let sessions = [try CatalogFixture.session(named: "linear", against: server, tools: filter)]

    // when
    let catalog = await MCPCatalogResolver.resolve(sessions: sessions)
    await CatalogFixture.tearDown(sessions, server)

    // then an explicit include takes priority over exclude
    #expect(catalog.tools.map(\.coordinate.remoteName) == ["keep"])
  }

  @Test("remote catalog metadata is redacted before it becomes provider-facing")
  func catalogMetadataRedacted() async throws {
    // given
    let secret = "mcp-token-value"
    let scripted = ScriptedMCPServer(
      list: ScriptedMCPServer.paged([
        [
          ScriptedMCPServer.tool(
            "search_\(secret)",
            description: "uses \(secret)",
            schema: .object([
              "type": .string("object"),
              "properties": .object(["\(secret)_query": .object(["description": .string(secret)])]),
            ])
          ),
        ],
      ])
    )
    let sessions = [try CatalogFixture.session(named: "docs", against: scripted)]

    // when
    let catalog = await MCPCatalogResolver.resolve(
      sessions: sessions,
      metadataRedactor: SecretRedactor(secretValues: [secret])
    )

    // then
    let resolved = try #require(catalog.tools.first)
    let parameters = try #require(CanonicalJSON.encode(resolved.parameters))
    let providerSurface = resolved.localName + resolved.description + parameters
    #expect(resolved.localName.contains(secret) == false)
    #expect(resolved.description.contains(secret) == false)
    #expect(providerSurface.contains(secret) == false)
    #expect(providerSurface.contains(SecretRedactor.replacement))

    await CatalogFixture.tearDown(sessions, scripted)
  }
}

private enum CatalogFixture {
  static let clientVersion = "0.0.0-test"

  static func config(named name: String, tools: MCPToolFilter = .allowAll) throws -> MCPServerConfig
  {
    try MCPServerConfig(name: name, url: "https://mcp.example.com/mcp", tools: tools)
  }

  static func session(
    named name: String,
    against scripted: ScriptedMCPServer,
    tools: MCPToolFilter = .allowAll
  ) throws -> MCPServerSession {
    MCPServerSession(
      config: try config(named: name, tools: tools),
      transportFactory: StubTransportFactory {
        try await scripted.makeTransport()
      },
      clientVersion: clientVersion
    )
  }

  static func tearDown(_ sessions: [MCPServerSession], _ servers: ScriptedMCPServer...) async {
    for session in sessions {
      await session.disconnect()
    }
    for server in servers {
      await server.stop()
    }
  }
}
