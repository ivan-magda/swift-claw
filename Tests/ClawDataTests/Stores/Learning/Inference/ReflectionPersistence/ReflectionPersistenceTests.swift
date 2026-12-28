import ClawCore
import Foundation
import Testing

@testable import ClawData

@Suite
struct ReflectionPersistenceTests {
  @Test
  func authorizationRechecksTheFrozenCutoff() throws {
    // given — preparation and claim happened before feedback changed
    let env = try BoundRunEnvironment.make()
    let fixture = try env.reflectionFixture()
    let key = LearningOperationKey(
      jobID: env.jobID,
      epoch: fixture.trigger.epoch,
      phase: .reflector,
      sourceDigest: fixture.trigger.digest.rawValue,
      promptVersion: ReflectorPrompt.v1.version,
      schemaVersion: ReflectorOutput.currentSchemaVersion,
      rubricVersion: ReflectorRubric.v1
    )
    let claim = try env.claim(key)
    try env.advanceFeedbackRevision()
    let authorization = reflectionAuthorization(env, fixture: fixture, claim: claim)

    // when
    let outcome = try env.learning.authorizeAndStartOperation(authorization, now: env.now)

    // then — trusting the earlier aggregate read would send obsolete context after this race
    #expect(outcome == .superseded)
    #expect(try env.operationState(claim.id) == .claimed)
    #expect(try env.providerCallID(claim.id) == nil)
  }
}

// MARK: - Authorization Fixture

private extension ReflectionPersistenceTests {
  func reflectionAuthorization(
    _ env: BoundRunEnvironment,
    fixture: BoundRunEnvironment.ReflectionFixture,
    claim: ClaimedOperation
  ) -> LearningAuthorization {
    LearningAuthorization(
      operationID: claim.id,
      carrier: CarrierAuthorization(
        sourceDigest: fixture.trigger.digest.rawValue,
        digest: CarrierDigest(rawValue: "frozen-carrier"),
        isPermitted: true
      ),
      estimatedTokens: 1_000,
      estimatedCostUSD: 0.01,
      configuredRoute: "openai-compatible/test-model",
      providerCallID: UUIDProviderCallIDGenerator().next(),
      budget: env.gate(proactiveCapUSD: BoundRunEnvironment.unboundedProactiveCapUSD),
      context: .reflection(ReflectionAuthorization(preparation: fixture.preparation))
    )
  }
}
