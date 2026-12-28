import Foundation
import Testing

@testable import ClawTools

@Suite
struct CanonicalURLTests {
  private func canonical(_ raw: String) -> String? {
    if case .success(let value) = CanonicalURL.canonicalize(raw) {
      return value
    }
    return nil
  }

  private func failure(_ raw: String) -> CanonicalURLError? {
    if case .failure(let error) = CanonicalURL.canonicalize(raw) {
      return error
    }
    return nil
  }

  @Test
  func grantMatchIsExactOnQueryBytes() {
    // given — any query-byte difference must produce a different canonical form
    let first = canonical("https://example.com/a?q=1")
    let second = canonical("https://example.com/a?q=2")

    // then
    #expect(first != nil)
    #expect(first != second)
  }

  @Test
  func refusesUserinfoAtCanonicalizationTime() {
    // given / when / then — before any approval prompt is built (§9.2)
    #expect(failure("https://user:pass@example.com/") == .userinfoPresent)
    #expect(failure("https://user@example.com/") == .userinfoPresent)
  }

  @Test
  func refusesNonAllowlistedSchemesAndPorts() {
    // given / when / then
    #expect(failure("ftp://example.com/") == .unsupportedScheme("ftp"))
    #expect(failure("file:///etc/passwd") == .unsupportedScheme("file"))
    #expect(failure("https://example.com:8443/") == .unsupportedPort(8443))
    // 80/443 allowed explicitly
    #expect(canonical("https://example.com:80/a") == "https://example.com:80/a")
  }
}
