import ClawCore
import ClawTestSupport
import Foundation
import Testing

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

@testable import ClawCoder

@Suite
struct CoderCommandRunnerTests {
  @Test
  func cancellationJoinsSurvivingGroup() async throws {
    // given
    let fixture = ProcessFixture()
    defer { fixture.cleanup() }
    let task = Task {
      defer { fixture.ready.open() }
      return await fixture.run(fixture.command(), tracking: .job(record: fixture.record)) {
        await fixture.output($0)
      }
    }
    defer { task.cancel() }
    await fixture.ready.wait()
    let pids = await fixture.pids
    try #require(pids.count == 2)
    let child = try #require(pids.last)

    // when
    task.cancel()
    let result = await task.value

    // then
    #expect(result.cancelled)
    #expect(!result.supervisionFailed)
    #expect(!result.timedOut)
    let cleanupResolved = result.cleanupResolved
    #expect(cleanupResolved)
    #expect(!fixture.isLive(child))
    #expect(fixture.stoppedAfterReap)
  }

  @Test
  func cancellationDuringLaunchReceiptStopsChild() async throws {
    // given
    let fixture = ProcessFixture()
    defer { fixture.cleanup() }
    let entered = AsyncGate()
    let release = AsyncGate()
    defer { release.open() }
    let task = Task {
      defer { entered.open() }
      return await fixture.run(
        fixture.command(arguments: ["-c", "exec /bin/sleep 600"]),
        tracking: .job { event in
          try await fixture.record(event)
          if case .didLaunch = event {
            entered.open()
            await release.waitIgnoringCancellation()
          }
        }
      ) { _ in }
    }
    defer { task.cancel() }
    await entered.wait()
    let pid = try #require(fixture.launchedPID)

    // when
    task.cancel()
    let exited = await fixture.waitForExit(pid)
    release.open()
    let result = await task.value

    // then
    #expect(exited)
    #expect(result.cancelled)
    #expect(!result.supervisionFailed)
    let cleanupResolved = result.cleanupResolved
    #expect(cleanupResolved)
  }

  @Test
  func failedLaunchReceiptCleansUp() async {
    // given
    let fixture = ProcessFixture()
    defer { fixture.cleanup() }

    // when
    let result = await fixture.run(
      fixture.command(),
      tracking: .job { event in
        try await fixture.record(event)
        if case .didLaunch = event {
          throw FixtureFailure.rejected
        }
      }
    ) { _ in }

    // then
    let cleanupResolved = result.cleanupResolved
    #expect(cleanupResolved)
    #expect(result.supervisionFailed)
    #expect(!result.diagnostics.isEmpty)
    #expect(fixture.stoppedAfterReap)
  }

  @Test
  func drainsBeyondDiagnosticLimit() async {
    // given
    let fixture = ProcessFixture()
    defer { fixture.cleanup() }
    let count = CoderCommandRunner.diagnosticByteLimit * 3
    let script = "head -c \(count) /dev/zero | tr '\\000' '\\377' >&2; printf done"

    // when
    let result = await fixture.run(
      fixture.command(arguments: ["-c", script]),
      tracking: .preApprovalReadOnly
    ) { data in
      await fixture.output(data)
    }

    // then
    let exitCode = result.exitCode
    let diagnosticCount = result.diagnostics.utf8.count
    #expect(exitCode == 0)
    #expect(diagnosticCount <= CoderCommandRunner.diagnosticByteLimit)
    #expect(diagnosticCount >= CoderCommandRunner.diagnosticByteLimit - 3)
    #expect(await fixture.text == "done")
    let cleanupResolved = result.cleanupResolved
    #expect(cleanupResolved)
  }
}
