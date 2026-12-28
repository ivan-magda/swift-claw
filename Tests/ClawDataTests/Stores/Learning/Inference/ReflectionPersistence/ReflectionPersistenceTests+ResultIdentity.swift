import ClawCore
import Foundation
import Testing

@testable import ClawData

extension ReflectionPersistenceTests {
  @Test
  func staleResultClosesAndChargesButPersistsNoArtifact() throws {
    // given — authorization succeeded before the source cutoff advanced
    let env = try BoundRunEnvironment.make()
    let fixture = try env.reflectionFixture()
    let started = try env.startReflector(fixture)
    let artifact = try env.candidate(fixture: fixture, operation: started)
    try env.advanceFeedbackRevision()

    // when
    let committed = try env.learning.finishOperation(
      env.reflectionResult(operation: started, product: .candidate(artifact)),
      now: env.now
    )

    // then — dropping the finish-time cutoff check would persist late output against newer state
    #expect(committed)
    #expect(try env.operationState(started.id) == .succeeded)
    #expect(try env.learningUsage(operationID: started.id).count == 1)
    #expect(try env.countRows(in: "learning_candidates") == 0)
    #expect(try env.learning.candidateArtifact(digest: artifact.digest) == nil)
  }
}
