import ClawCore
import Testing

@testable import ClawAuth

@Suite
struct ChatGPTModelCatalogSlugTests {
  @Test(arguments: [
    "gpt\n5",
    "$(id)",
    "-gpt-5.4",
    "gpt\u{200B}5",
    String(repeating: "a", count: 201),
  ])
  func anUnsafeSlugNeverReachesTheCatalog(slug: String) throws {
    // given
    let payload = JSONValue.object([
      "models": .array([
        .object(["slug": .string(slug)]),
        .object(["slug": .string("gpt-5.4")]),
      ]),
    ])

    // when
    let models = try ChatGPTModelCatalog.eligibleModels(in: payload)

    // then
    #expect(models.map(\.slug) == ["gpt-5.4"])
  }
}
