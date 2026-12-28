import Foundation
import Testing

@testable import ClawCore

@Suite
struct AdmissionTests {
  @Test
  func exactLoadedSecretLeakIsRejectedBeforeCanonicalBytesPersist() {
    // given
    let secret = "credential-with-quote-\"-and-newline\nvalue"

    // when
    let result = AdmissionValidator.validatedReplacement(
      jobID: 41,
      lessons: ["Never print \(secret) to the owner."],
      redactor: SecretRedactor(secretValues: [secret])
    )

    // then
    #expect(result == .failure(.secretLeak))
  }
}
