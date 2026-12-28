import ClawCore
import ClawTestSupport
import Foundation
import Testing

@testable import ClawGateway

@Suite
struct ReflectionOperationRunnerTests {
  @Test(arguments: CandidateSecret.allCases)
  func candidateSecretNeverPersists(_ spelling: CandidateSecret) async throws {
    // given
    let secret = spelling.value
    let env = try ReflectionRunEnvironment.make(
      reply: try candidateReply(lesson: "Keep \(secret) out of durable lessons."),
      secretValues: [secret]
    )

    // when
    await env.runner.runReflection(trigger: env.trigger, now: env.now)

    // then — checking only the outbound carrier would persist a newly generated secret, and
    // scanning only JSON-encoded bytes misses secrets whose quote, slash, or newline is escaped;
    // the paid call still closes and charges without persisting candidate or lesson bytes
    #expect(await env.provider.requests.count == 1)
    #expect(try env.operationState() == .failed)
    #expect(try env.failureCode() == .schemaInvalid)
    #expect(try env.reflectionUsageCount() == 1)
    #expect(try env.rowCount("learning_candidates") == 0)
    #expect(try env.reflectorLessonSetCount() == 0)
  }

  @Test
  func admissionFailureAfterDurableFinishNeverRepeatsTheProviderCall() async throws {
    // given
    let logs = RecordingLogCapture()
    let env = try ReflectionRunEnvironment.make(admissionFails: true, logger: logs.logger())

    // when
    await env.runner.runReflection(trigger: env.trigger, now: env.now)
    await env.runner.runReflection(trigger: env.trigger, now: env.now)

    // then — coupling admission to the finish error path can misreport or retry a paid reflection
    // even though its operation, usage, and candidate already committed durably.
    #expect(await env.provider.requests.count == 1)
    #expect(try env.operationState() == .succeeded)
    #expect(try env.reflectionUsageCount() == 1)
    #expect(try env.rowCount("learning_candidates") == 1)
    #expect(try env.rowCount("learning_trials") == 0)
    #expect(try env.rowCount("learning_decisions") == 0)
    #expect(env.runnerLearning.admissionAttempts == 1)
    #expect(
      logs.entries.contains { entry in
        entry.message.contains("admission was deferred")
      }
    )
    #expect(
      logs.entries.contains { entry in
        entry.message.contains("could not be committed")
      } == false
    )
  }
}

// MARK: - JSON Reads

private extension ReflectionOperationRunnerTests {
  func candidateReply(lesson: String) throws -> String {
    let object: [String: Any] = ["schema_version": 1, "candidate": ["lessons": [lesson]]]
    let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    guard let reply = String(data: bytes, encoding: .utf8) else {
      throw StoreError.unexpected("candidate reply was not UTF-8")
    }
    return reply
  }
}

enum CandidateSecret: CaseIterable, Sendable {
  case plain
  case quote
  case backslash
  case newline

  var value: String {
    switch self {
    case .plain:
      "secret-in-candidate-99"
    case .quote:
      "secret\"quoted"
    case .backslash:
      "secret\\backslash"
    case .newline:
      "secret\nnewline"
    }
  }
}
