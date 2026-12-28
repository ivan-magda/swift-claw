import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import Testing

@testable import ClawGateway

struct CoderServiceTests {
  @Test
  func cancelKeepsReservationUntilJoined() async throws {
    // given
    let script = ScriptedCoderBackend.Invocation(
      result: CoderServiceFixture.result(),
      holdCleanup: true
    )
    let fixture = try CoderServiceFixture(scripts: [script])
    defer { fixture.cleanup() }
    try await fixture.service.start()
    let first = try await fixture.submitFirst()
    await fixture.backend.started.wait()
    let cancelReturned = AsyncGate()
    // when
    let cancellation = Task {
      let value = try await fixture.service.cancel(id: first.id, context: fixture.ownerContext)
      cancelReturned.open()
      return value
    }
    let returnedPromptly = await cancelReturned.waitUntilOpen()
    // then
    #expect(returnedPromptly)
    let reservation = Result {
      try fixture.store.job(id: first.id)?.slotReserved
    }
    script.allowCleanup.open()
    let stopped = try await cancellation.value
    await fixture.jobFinished.wait()
    #expect(stopped.state == .stopping)
    #expect(try reservation.get() == true)
    #expect(try fixture.store.job(id: first.id)?.slotReserved == false)
    #expect(try fixture.store.job(id: first.id)?.state == .cancelled)
    try await fixture.service.shutdown()
  }

  @Test
  func duplicateSubmissionDoesNotRelaunch() async throws {
    // given
    let fixture = try CoderServiceFixture()
    defer { fixture.cleanup() }
    try await fixture.service.start()
    // when
    let first = try await fixture.submitFirst()
    await fixture.backend.started.wait()
    let duplicate = try await fixture.submitFirst()
    fixture.backend.releaseAll()
    await fixture.jobFinished.wait()
    // then
    #expect(duplicate.id == first.id)
    #expect(await fixture.backend.startedJobIDs == [first.id])
    #expect(try fixture.reports().count == 1)
    try await fixture.service.shutdown()
  }

  @Test
  func admissionCannotResumeAfterShutdown() async throws {
    // given
    let fixture = try CoderServiceFixture()
    defer { fixture.cleanup() }
    try await fixture.service.start()
    await fixture.preparer.configure(hold: true)
    let proceed = fixture.preparer.proceed
    defer { proceed.open() }
    // when
    let submission = Task {
      try await fixture.submitFirst()
    }
    await fixture.preparer.entered.wait()
    try await fixture.service.shutdown()
    proceed.open()
    // then
    await #expect(throws: CoderError.self) {
      try await submission.value
    }
    #expect(try fixture.store.reservedJobs().isEmpty)
    #expect(await fixture.backend.startedJobIDs.isEmpty)
  }

  @Test
  func groupJobControlRequiresOriginalRequesterAndTopic() async throws {
    // given
    let fixture = try CoderServiceFixture(groupChatID: -700, threadID: 19)
    try await fixture.withJoinedCleanup {
      try await fixture.service.start()
      let job = try await fixture.submitFirst()
      let otherScopes: [(Int64, Int64?, Int64?)] = [(88, -700, 19), (7, -700, 20), (7, nil, nil)]

      // when
      for (offset, scope) in otherScopes.enumerated() {
        let caller = try CoderServiceFixture.context(
          queue: fixture.queue,
          prepared: fixture.prepared,
          index: Int64(offset + 2),
          ownerID: scope.0,
          groupChatID: scope.1,
          threadID: scope.2
        )
        await #expect(throws: CoderError.forbidden) {
          try await fixture.service.status(id: job.id, context: caller)
        }
        await #expect(throws: CoderError.forbidden) {
          try await fixture.service.cancel(id: job.id, context: caller)
        }
      }
      let requester = try CoderServiceFixture.context(
        queue: fixture.queue,
        prepared: fixture.prepared,
        index: 6,
        groupChatID: -700,
        threadID: 19
      )
      let visible = try await fixture.service.status(id: job.id, context: requester)
      let cancellation = try await fixture.service.cancel(id: job.id, context: requester)

      // then
      #expect(visible.id == job.id)
      #expect(cancellation.state == .stopping)
    }
  }
}
