import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import GRDB
import Testing

@testable import ClawGateway

extension CoderServiceTests {
  @Test(arguments: [false, true])
  func persistenceFailureIsUnhealthyAndReserved(receiptWrite: Bool) async throws {
    // given
    let fixture = try CoderServiceFixture()
    defer { fixture.cleanup() }
    try await fixture.service.start()
    try await fixture.queue.write { db in
      if receiptWrite {
        try db.execute(
          sql: """
            CREATE TRIGGER fail_coder_receipt BEFORE UPDATE OF process_ownership ON coder_jobs
            BEGIN SELECT RAISE(ABORT, 'receipt write failed'); END
            """
        )
      } else {
        try db.execute(
          sql: """
            CREATE TRIGGER fail_coder_notice BEFORE INSERT ON outbound_deliveries
            WHEN NEW.approval_id IS NULL BEGIN SELECT RAISE(ABORT, 'report write failed'); END
            """
        )
      }
    }
    let job = try await fixture.submitFirst()
    await fixture.backend.started.wait()
    let finished = AsyncGate()
    let running = Task {
      defer { finished.open() }
      try await fixture.service.run()
    }
    // when
    fixture.backend.releaseAll()
    let finishedWithoutCancellation = await finished.waitUntilOpen()
    if !finishedWithoutCancellation {
      running.cancel()
    }
    let outcome = await running.result
    // then
    #expect(finishedWithoutCancellation)
    guard case .failure(let error) = outcome, case .persistence = error as? CoderServiceFailure
    else {
      Issue.record("Service did not propagate terminal persistence failure")
      return
    }
    #expect(try fixture.store.job(id: job.id)?.slotReserved == true)
    #expect(try fixture.store.job(id: job.id)?.result == nil)
    #expect(try fixture.reports().isEmpty)
    #expect(!fixture.jobFinished.isOpen)
  }
}
