import ClawCore
import Foundation
import Testing

@testable import ClawData

@Suite
struct RollbackTests {
  @Test
  func rollbackClosesATrialDependingOnTheWithdrawnBase() throws {
    // given
    let env = try BoundRunEnvironment.promotionEnvironment()
    _ = try env.positiveTrialRun()
    _ = try env.positiveTrialRun()
    let promotion = try env.promoteTrial()
    let fixture = AdmissionStoreFixture(env: env)
    let next = try fixture.persistedCandidate(lessons: ["Consult the complete archive."])
    _ = try env.learning.admitCandidate(
      digest: next.digest,
      redactor: SecretRedactor(secretValues: []),
      now: env.now
    )

    let inFlight = try env.runningBoundRun()

    // when
    let rollback = try env.learning.rollback(
      .safety(
        promotionID: promotion.decisionID,
        receiptDigest: SHA256Digest.hex("bad base"),
        failure: .security
      ),
      now: env.now
    )

    // then
    #expect(rollback?.result == .rolledBack)
    #expect(try env.learning.openTrial(jobID: env.jobID) == nil)
    #expect(try env.learning.binding(runID: inFlight)?.effectiveDigest == next.replacement.digest)
    _ = try env.runs.commitAssistantTurn(env.assistantTurn(runID: inFlight), now: env.now)
    let nextRun = try env.runningBoundRun()
    #expect(
      try env.learning.binding(runID: nextRun)?.effectiveDigest == promotion.inputs.baseDigest
    )
  }
}
