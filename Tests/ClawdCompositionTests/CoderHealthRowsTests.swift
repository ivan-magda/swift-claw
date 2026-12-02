import ClawCore
import ClawGateway
import Testing

@testable import clawd

@Suite
struct CoderHealthRowsTests {
  @Test
  func pathRowUsesIrregularPluralForSeveralDirectories() throws {
    // given
    let config = CoderConfig(
      enabled: true,
      maxConcurrentJobs: 1,
      jobTimeoutSeconds: 60,
      executable: "codex",
      profile: nil,
      configHome: nil,
      searchPath: "/usr/bin:/bin"
    )

    // when
    let rows = CoderHealthRows.unavailable(config: config)

    // then
    let path = try #require(
      rows.first {
        $0.key == CoderHealthRows.Key.path
      }
    )
    #expect(path.value == "2 directories")
  }
}
