import Foundation
import Testing

@testable import ClawCore

@Suite
struct JournalValueTests {
  @Test(arguments: ["owner", "proposal", "evidence"])
  func durableDecodeRechecksSourceBounds(_ field: String) throws {
    // given — a stored record whose source text has been enlarged outside the constructor.
    let source = try JournalSource(
      id: "message:42",
      scope: JournalScope(ownerUserID: 42, timeZoneID: "UTC"),
      sessionID: 7,
      occurredAt: Date(timeIntervalSince1970: 0),
      day: #require(JournalDay(isoDate: "2026-10-08")),
      ownerText: "Owner",
      assistantText: "Answer",
      supportingProposal: JournalProposal(sourceID: "message:41", text: "Proposal"),
      coderJobID: nil,
      evidence: [
        JournalEvidence(
          outcome: .workerReportedChecks,
          jobID: nil,
          name: "Checks",
          detail: "Passed"
        ),
      ]
    )
    let encoded = try JSONEncoder().encode(source)
    var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    switch field {
    case "proposal":
      var proposal = try #require(object["supportingProposal"] as? [String: Any])
      proposal["text"] = String(repeating: "p", count: JournalLimits.proposalGraphemes + 1)
      object["supportingProposal"] = proposal
    case "evidence":
      var evidence = try #require(object["evidence"] as? [[String: Any]])
      evidence[0]["detail"] = String(
        repeating: "d",
        count: JournalLimits.evidenceFieldGraphemes + 1
      )
      object["evidence"] = evidence
    default:
      object["ownerText"] = String(repeating: "a", count: JournalLimits.ownerTextGraphemes + 1)
    }
    let enlarged = try JSONSerialization.data(withJSONObject: object)

    // when / then
    #expect(throws: JournalValueError.self) {
      _ = try JSONDecoder().decode(JournalSource.self, from: enlarged)
    }
  }
}
