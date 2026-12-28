import ClawCore
import Foundation
import Testing

@Suite
struct TrialResolutionTests {
  @Test
  func negativeAndHardVetoPrecedeUnresolvedAndPositiveInputs() {
    // given
    let trial = fixtureTrial(consumed: 3, hardVetoes: [.staleControlState])
    let assignments = [
      fixtureAssignment(runID: 1, outcome: .positive),
      fixtureAssignment(runID: 2, outcome: .negative(issueCodes: ["bad"])),
      fixtureAssignment(runID: 3),
    ]

    // when
    let withVeto = TrialPolicy.decide(
      trial: trial,
      assignments: assignments,
      now: trial.decisionDeadline
    )
    let withoutVeto = TrialPolicy.decide(
      trial: fixtureTrial(consumed: 3),
      assignments: assignments,
      now: trial.decisionDeadline
    )

    // then
    #expect(withVeto == .fallback(reason: .hardVeto))
    #expect(withoutVeto == .fallback(reason: .negativeOutcome))
  }
}

// MARK: - Fixtures

private func fixtureTrial(
  admittedAt: Date = Date(timeIntervalSince1970: 1_000),
  consumed: Int = 0,
  state: LearningTrialState = .open,
  hardVetoes: Set<HardVeto> = []
) -> LearningTrial {
  LearningTrial(
    identity: LearningTrialIdentity(trialID: 11, jobID: 7, epoch: LearningEpoch(2), generation: 3),
    baseDigest: LessonSetDigest(rawValue: String(repeating: "a", count: 64)),
    baseRevision: StableRevision(4),
    candidateDigest: CandidateDigest(rawValue: String(repeating: "b", count: 64)),
    replacementDigest: LessonSetDigest(rawValue: String(repeating: "c", count: 64)),
    algorithm: .v1,
    admittedAt: admittedAt,
    cohortCutoff: admittedAt,
    maxAssignments: TrialAdmissionPolicy.maximumAssignments,
    consumedAssignments: consumed,
    assignmentDeadline: admittedAt.addingTimeInterval(TrialAdmissionPolicy.assignmentWindow),
    decisionDeadline: admittedAt.addingTimeInterval(TrialAdmissionPolicy.decisionWindow),
    state: state,
    hardVetoes: hardVetoes
  )
}

private func fixtureAssignment(
  runID: Int64,
  outcome: EffectiveOutcome? = nil,
  hardVetoes: Set<HardVeto> = []
) -> TrialAssignment {
  let evidence = outcome.map { outcome in
    ResolvedRunEvidence(
      effective: ResolvedOutcome(
        outcome: outcome,
        ownerConfirmed: false,
        evaluationRequired: true,
        hardVetoes: hardVetoes
      ),
      evaluationDigest: EvaluationDigest(rawValue: String(repeating: "d", count: 64)),
      correctionEventDigest: nil,
      effectiveFeedbackRevision: FeedbackRevision(0)
    )
  }
  return TrialAssignment(
    identity: TrialAssignmentIdentity(trial: fixtureTrial().identity, runID: runID),
    assignedAt: Date(timeIntervalSince1970: 1_001),
    state: evidence == nil ? .learningOutcomeUnresolved : .learningOutcomeResolved,
    resolvedEvidence: evidence,
    resolvedAt: evidence == nil ? nil : Date(timeIntervalSince1970: 1_002)
  )
}
