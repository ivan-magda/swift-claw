import ClawCore
import Foundation
import GRDB

@testable import ClawData

struct AdmissionStoreFixture {
  let env: BoundRunEnvironment

  static func make() throws -> AdmissionStoreFixture {
    AdmissionStoreFixture(env: try BoundRunEnvironment.make())
  }

  func persistedCandidate(
    lessons: [String] = ["Report only material changes."]
  ) throws -> CandidateArtifact {
    let reflection = try env.reflectionFixture()
    let operation = try env.startReflector(reflection)
    let artifact = try env.candidate(fixture: reflection, operation: operation, lessons: lessons)
    guard try env.learning.finishOperation(
      env.reflectionResult(operation: operation, product: .candidate(artifact)),
      now: env.now
    )
    else {
      throw StoreError.unexpected("fixture candidate did not persist")
    }
    return artifact
  }

  func admissionAuditCount() throws -> Int {
    try env.queue.read { db in
      try Int.fetchOne(
        db,
        sql: "SELECT COUNT(*) FROM audit_events WHERE action = ?",
        arguments: [AuditAction.learningCandidateAdmitted.rawValue]
      ) ?? -1
    }
  }

  func candidate(for digest: CandidateDigest) throws -> CandidateArtifact? {
    try env.learning.candidateArtifact(digest: digest)
  }

  func failAdmissionAudit() throws {
    try env.queue.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER fail_admission_audit BEFORE INSERT ON audit_events
          WHEN NEW.action = '\(AuditAction.learningCandidateAdmitted.rawValue)'
          BEGIN SELECT RAISE(ABORT, 'forced audit failure'); END
          """
      )
    }
  }

  func admittedReview(for candidate: CandidateArtifact) -> CandidateReviewNotice {
    let expiry = env.now.addingTimeInterval(2_592_000)
    let candidateIdentity = candidate.digest.rawValue.prefix(8)
    var targets = [
      NewFeedbackTarget(
        nonce: "candidate-\(candidateIdentity)",
        jobID: candidate.manifest.jobID,
        epoch: candidate.manifest.epoch,
        subjectKind: .candidate,
        subjectDigest: candidate.digest.rawValue,
        allowedActions: [.candidateReject, .candidateEdit],
        ownerUserID: 777,
        chatID: 777,
        expiresAt: expiry
      ),
    ]
    targets += candidate.manifest.evaluations.enumerated().map { index, evaluation in
      NewFeedbackTarget(
        nonce: "evaluation-\(index)-\(candidateIdentity)",
        jobID: candidate.manifest.jobID,
        epoch: candidate.manifest.epoch,
        subjectKind: .evaluation,
        subjectDigest: evaluation.digest.rawValue,
        allowedActions: [.evaluationConfirm, .evaluationDispute],
        ownerUserID: 777,
        chatID: 777,
        expiresAt: expiry
      )
    }
    let subject = CandidateReviewIdentity.digest(candidateDigest: candidate.digest)
    let payload = "Review this candidate."
    let markup = FeedbackKeyboard.candidateReviewMarkup(
      targets: targets,
      evaluations: candidate.manifest.evaluations
    )
    return CandidateReviewNotice(
      candidateDigest: candidate.digest,
      state: .admitted,
      subjectDigest: subject,
      targets: targets,
      chunks: [
        LearningNoticeChunk(
          subjectDigest: subject,
          ordinal: 0,
          chatID: 777,
          payload: payload,
          payloadHash: ContentHash.fnv1a(payload),
          replyMarkup: markup
        ),
      ]
    )
  }
}
