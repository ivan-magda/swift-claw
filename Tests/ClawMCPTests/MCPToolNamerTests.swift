import Testing

@testable import ClawMCP

@Suite("MCP tool namer")
struct MCPToolNamerTests {
  @Test("names that fold together get deterministic numeric suffixes")
  func suffixesCollisions() {
    // given — distinct remote names that sanitize to the same fragment
    let coordinates = [
      MCPToolCoordinate(server: "linear", remoteName: "list issues"),
      MCPToolCoordinate(server: "linear", remoteName: "list-issues"),
      MCPToolCoordinate(server: "linear", remoteName: "list.issues"),
    ]

    // when
    let names = MCPToolNamer.assign(coordinates)

    // then
    #expect(
      names == [
        "mcp__linear__list_issues",
        "mcp__linear__list_issues_2",
        "mcp__linear__list_issues_3",
      ]
    )
    #expect(MCPToolNamer.assign(coordinates) == names)
  }
}
