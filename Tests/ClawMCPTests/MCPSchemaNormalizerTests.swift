import ClawCore
import Testing

@testable import ClawMCP

@Suite("MCP schema normalizer")
struct MCPSchemaNormalizerTests {
  @Test("references follow a promoted nested definitions map with escaped pointer segments")
  func rewritesNestedDefinitionReferences() throws {
    // given
    let schema = JSONValue.object([
      "type": .string("object"),
      "properties": .object([
        "nested/name": .object([
          "definitions": .object(["Value": .object(["type": .string("string")])]),
          "properties": .object([
            "value": .object(["$ref": .string("#/properties/nested~1name/definitions/Value")]),
          ]),
        ]),
      ]),
    ])

    // when
    let normalized = MCPSchemaNormalizer.normalize(schema)
    let nested = try #require(
      normalized.objectValue?["properties"]?.objectValue?["nested/name"]?.objectValue
    )
    let reference = nested["properties"]?.objectValue?["value"]?.objectValue?["$ref"]

    // then
    #expect(reference == .string("#/properties/nested~1name/$defs/Value"))
  }

  @Test("repairs reach nested schemas through items and $defs")
  func repairsNestedSchemas() throws {
    // given
    let schema = JSONValue.object([
      "type": .string("object"),
      "properties": .object([
        "issues": .object([
          "type": .string("array"),
          "items": .object([
            "properties": .object(["id": .object(["type": .string("string")])]),
            "required": .array([.string("id"), .string("ghost")]),
          ]),
        ]),
      ]),
    ])

    // when
    let normalized = MCPSchemaNormalizer.normalize(schema)
    let items = try #require(
      normalized.objectValue?["properties"]?.objectValue?["issues"]?.objectValue?["items"]?
        .objectValue
    )

    // then
    #expect(items["type"] == .string("object"))
    #expect(items["required"] == .array([.string("id")]))
  }
}
