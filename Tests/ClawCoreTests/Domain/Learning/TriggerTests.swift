import ClawCore
import Foundation
import Testing

@Suite
struct TriggerTests {
  @Test
  func oneRunCountsOnlyOncePerCode() {
    // given
    let window = [outcome(runID: 1, codes: ["a", "a"])]

    // when
    let trigger = LearningTrigger.detect(window: window, corrections: [])

    // then
    #expect(trigger == nil)
  }
}

// MARK: - Fixtures

private let compatibility = CompatibilityDigest(rawValue: "compatible")

// swiftlint:disable:next function_default_parameter_at_end
private func outcome(
  runID: Int64,
  codes: [String],
  outcome: EffectiveOutcome? = nil,
  occurrenceAt: Date = Date(timeIntervalSince1970: 4_999_999),
  completedAt: Date = Date(timeIntervalSince1970: 5_000_000),
  compatibility: CompatibilityDigest = compatibility,
  trialID: Int64? = nil,
  evidenceDigest: EvidenceDigest? = nil
) -> EffectiveEvaluation {
  EffectiveEvaluation(
    runID: runID,
    jobID: 11,
    epoch: LearningEpoch(1),
    stableDigest: LessonSetDigest(rawValue: "stable-v1"),
    evidenceDigest: evidenceDigest ?? EvidenceDigest(rawValue: "evidence-\(runID)"),
    compatibility: compatibility,
    occurrenceAt: occurrenceAt,
    evaluatorCompletedAt: completedAt,
    trialID: trialID,
    outcome: outcome ?? .negative(issueCodes: codes),
    feedbackRevision: FeedbackRevision(1)
  )
}
