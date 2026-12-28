import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawGateway

@Suite
struct JournalSourceCaptureTests {
  @Test
  func captureRedactsBeforePersistableBounds() throws {
    // given
    let secret = "sensitive-boundary-secret"
    let text = String(repeating: "x", count: 1_325) + secret + String(repeating: "y", count: 9_000)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let scope = JournalScope(ownerUserID: 42, timeZoneID: "UTC")
    let input = JournalExchangeInput(
      admission: JournalExchangeAdmission(
        scope: scope,
        sourceTimestamp: now,
        sourceDay: JournalDay.containing(now, timeZone: .gmt)
      ),
      sessionID: 1,
      triggerMessageID: 2,
      ownerText: text,
      supportingProposal: JournalExchangeInput.Proposal(
        sourceID: "message:1",
        text: String(repeating: "x", count: 660) + secret + String(repeating: "y", count: 9_000)
      )
    )
    let capture = JournalSourceCapture(
      policy: JournalPolicy(enabled: true, ownerUserID: 42, timeZoneID: "UTC"),
      redact: SecretRedactor(secretValues: [secret]).redact
    )

    // when
    let outcome = try #require(capture.exchange(input: input, reply: text, evidence: []))
    guard case .source(let source) = outcome else {
      Issue.record("Expected a prepared source")
      return
    }
    let serialized = try #require(String(data: JSONEncoder().encode(source), encoding: .utf8))

    // then
    #expect(source.ownerText.count <= JournalLimits.ownerTextGraphemes)
    #expect(source.assistantText.count <= JournalLimits.assistantTextGraphemes)
    #expect(!serialized.contains(secret))
    #expect(!serialized.contains("sensi"))
    #expect(try #require(source.supportingProposal).text.count <= JournalLimits.proposalGraphemes)
    #expect(source.occurredAt == now)
    #expect(source.ownerText.hasSuffix(String(repeating: "y", count: 100)))
  }
}
