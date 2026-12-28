import ClawAgent
import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawGateway

@Suite
struct RuntimeShutdownCoordinatorTests {
  @Test
  func skipsDependentCleanupAndReturnsRunIDsOnLaneTimeout() async throws {
    // given
    let recorder = StepRecorder()
    let coordinator = Self.coordinator()

    // when
    let outcome = await coordinator.shutDown(
      daemonError: nil,
      laneDrain: .timedOut(activeRunIDs: [5, 9]),
      dependent: Self.recordingCleanup(into: recorder)
    )

    // then — steps 3-5 are refused entirely, and the active run IDs are handed back untouched.
    #expect(await recorder.events == [])
    guard case .fatalLaneTimeout(let activeRunIDs) = outcome else {
      Issue.record("expected fatalLaneTimeout, got \(outcome)")
      return
    }
    #expect(activeRunIDs == [5, 9])
  }

  private static func coordinator() -> RuntimeShutdownCoordinator {
    RuntimeShutdownCoordinator(logger: TestLog.silent, redactor: SecretRedactor(secretValues: []))
  }

  /// Cleanup closures that record their step name in order; an optional error lets a test throw from
  /// the credential commit or the LLM close after recording, so a throwing step still proves it ran.
  private static func recordingCleanup(
    into recorder: StepRecorder,
    credentialError: (any Error)? = nil,
    llmError: (any Error)? = nil
  ) -> RuntimeShutdownCoordinator.DependentCleanup {
    RuntimeShutdownCoordinator.DependentCleanup(
      commitCredentials: {
        await recorder.record("credential")
        if let credentialError {
          throw credentialError
        }
      },
      closeLLMClient: {
        await recorder.record("llm")
        if let llmError {
          throw llmError
        }
      },
      closeTelegramClient: {
        await recorder.record("telegram")
      },
      closeToolClient: {
        await recorder.record("tool")
      }
    )
  }
}

private actor StepRecorder {
  private(set) var events: [String] = []

  func record(_ name: String) {
    events.append(name)
  }
}
