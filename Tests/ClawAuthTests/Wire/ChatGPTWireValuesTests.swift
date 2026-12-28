import ClawCore
import Foundation
import Testing

@testable import ClawAuth

@Suite
struct ChatGPTWireValuesTests {
  @Test
  func safeRemoteDiagnosticRedactsATokenThatEscapesSplitInTheRemoteText() {
    // given
    // A server echoing our token with an escape wedged into it would defeat a redactor that
    // scrubbed before sanitizing: stripping the escape afterwards would reassemble the secret.
    let token = "secret-token-value"
    let remote = "echo sec\u{1B}[0mret-token-value done"

    // when
    let safe = ChatGPTWireValues.safeRemoteDiagnostic(remote, redacting: [token], maxBytes: 200)

    // then
    #expect(safe.contains(token) == false)
    #expect(safe == "echo \(SecretRedactor.replacement) done")
  }

  @Test
  func safeRemoteDiagnosticRedactsBeforeItTruncatesSoNoTokenSurvivesInThePrefix() {
    // given
    let token = "leading-secret"
    let remote = "\(token) then a very long tail \(String(repeating: "z", count: 400))"

    // when
    let safe = ChatGPTWireValues.safeRemoteDiagnostic(remote, redacting: [token], maxBytes: 64)

    // then
    #expect(safe.contains(token) == false)
    #expect(safe.hasPrefix(SecretRedactor.replacement))
    #expect(safe.utf8.count <= 64)
  }
}
