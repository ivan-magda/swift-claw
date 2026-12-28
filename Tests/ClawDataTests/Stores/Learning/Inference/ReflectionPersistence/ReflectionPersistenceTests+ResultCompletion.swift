import ClawCore
import Foundation
import GRDB
import Testing

@testable import ClawData

extension ReflectionPersistenceTests {
  @Test
  func artifactConstraintFailureRollsBackClosureAndSpend() throws {
    // given — the same immutable artifact already exists, forcing the terminal transaction to fail
    let env = try BoundRunEnvironment.make()
    let fixture = try env.reflectionFixture()
    let started = try env.startReflector(fixture)
    let artifact = try env.candidate(fixture: fixture, operation: started)
    try env.queue.write { db in
      try ScheduledLearningStoreGRDB.recordCandidateArtifact(db, artifact: artifact, now: env.now)
    }

    // when
    let failure: StoreError?
    do {
      _ = try env.learning.finishOperation(
        env.reflectionResult(operation: started, product: .candidate(artifact)),
        now: env.now
      )
      failure = nil
    } catch let error {
      failure = error
    }

    // then — committing operation or usage before the candidate INSERT would leave a torn result
    #expect(failure != nil)
    #expect(try env.operationState(started.id) == .started)
    #expect(try env.learningUsage(operationID: started.id).isEmpty)
    #expect(try env.countRows(in: "learning_candidates") == 1)
  }
}
