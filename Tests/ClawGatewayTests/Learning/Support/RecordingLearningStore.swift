import ClawCore
import Foundation

@testable import ClawData

/// Injects admission and boot reconciliation failures around the real SQLite store.
final class RecordingLearningStore: ScheduledLearningStore, @unchecked Sendable {
  func sweepRetention(now: Date) throws(StoreError) -> RetentionSweepResult {
    try base.sweepRetention(now: now)
  }

  private let lock = NSLock()
  private let base: ScheduledLearningStoreGRDB
  private let admissionFails: Bool
  private var admissions = 0
  private var bootReconciliationFails = false

  init(base: ScheduledLearningStoreGRDB, admissionFails: Bool = false) {
    self.base = base
    self.admissionFails = admissionFails
  }

  var admissionAttempts: Int {
    lock.withLock {
      admissions
    }
  }

  var failBootReconciliation: Bool {
    get {
      lock.withLock {
        bootReconciliationFails
      }
    }
    set {
      lock.withLock {
        bootReconciliationFails = newValue
      }
    }
  }

  func applyTrialDecision(
    _ decision: TrialDecision,
    trial: LearningTrial,
    feedbackRevision: FeedbackRevision,
    now: Date
  ) throws(StoreError) -> DecisionReceipt? {
    try base.applyTrialDecision(
      decision,
      trial: trial,
      feedbackRevision: feedbackRevision,
      now: now
    )
  }

  func rollback(_ trigger: RollbackTrigger, now: Date) throws(StoreError) -> DecisionReceipt? {
    try base.rollback(trigger, now: now)
  }

  func commitPromotionReply(
    updateID: Int64,
    target: NewFeedbackTarget,
    chunks: [LearningNoticeChunk],
    now: Date
  ) throws(StoreError) -> PromotionReplyOutcome {
    try base.commitPromotionReply(updateID: updateID, target: target, chunks: chunks, now: now)
  }

  func currentPromotion(jobID: Int64) throws(StoreError) -> DecisionReceipt? {
    try base.currentPromotion(jobID: jobID)
  }

  func learningView(jobID: Int64?) throws(StoreError) -> [JobLearningView] {
    try base.learningView(jobID: jobID)
  }

  func applyReset(
    updateID: Int64,
    jobID: Int64,
    now: Date
  ) throws(StoreError) -> ConfirmedLearningResetResult {
    try base.applyReset(updateID: updateID, jobID: jobID, now: now)
  }

  func feedbackTarget(nonce: String) throws(StoreError) -> FeedbackTarget? {
    try base.feedbackTarget(nonce: nonce)
  }

  func consumeAndAppendEvent(_ tap: FeedbackTap, now: Date) throws(StoreError) -> FeedbackOutcome {
    try base.consumeAndAppendEvent(tap, now: now)
  }

  func consumeAndOpenChallenge(
    _ tap: FeedbackTap,
    prompt: [LearningNoticeChunk],
    now: Date
  ) throws(StoreError) -> FeedbackOutcome {
    try base.consumeAndOpenChallenge(tap, prompt: prompt, now: now)
  }

  func consumeChallenge(id: Int64, payload: String, now: Date) throws(StoreError) -> FeedbackOutcome
  {
    try base.consumeChallenge(id: id, payload: payload, now: now)
  }

  func liveChallenge(ownerUserID: Int64, chatID: Int64) throws(StoreError) -> FeedbackChallenge? {
    try base.liveChallenge(ownerUserID: ownerUserID, chatID: chatID)
  }

  func admitCandidate(
    digest: CandidateDigest,
    redactor: SecretRedactor,
    now: Date
  ) throws(StoreError) -> AdmissionOutcome {
    lock.withLock {
      admissions += 1
    }
    guard admissionFails == false else {
      throw .unexpected("injected admission failure")
    }
    return try base.admitCandidate(digest: digest, redactor: redactor, now: now)
  }

  func approveCandidate(
    _ approval: CandidateApproval,
    redactor: SecretRedactor,
    now: Date
  ) throws(StoreError) -> AdmissionOutcome {
    try base.approveCandidate(approval, redactor: redactor, now: now)
  }

  func editCandidate(
    _ edit: CandidateEdit,
    redactor: SecretRedactor,
    now: Date
  ) throws(StoreError) -> AdmissionOutcome {
    try base.editCandidate(edit, redactor: redactor, now: now)
  }

  func commitCandidateReview(
    _ review: CandidateReviewNotice,
    now: Date
  ) throws(StoreError) -> Bool {
    try base.commitCandidateReview(review, now: now)
  }

  func authorizeAndStartOperation(
    _ authorization: LearningAuthorization,
    now: Date
  ) throws(StoreError) -> AuthorizeOutcome {
    try base.authorizeAndStartOperation(authorization, now: now)
  }

  func lessonSet(jobID: Int64, digest: LessonSetDigest) throws(StoreError) -> LessonSet? {
    try base.lessonSet(jobID: jobID, digest: digest)
  }

  func binding(runID: Int64) throws(StoreError) -> RunLearningBinding? {
    try base.binding(runID: runID)
  }

  func openTrial(jobID: Int64) throws(StoreError) -> LearningTrial? {
    try base.openTrial(jobID: jobID)
  }

  func recomputeAssignment(runID: Int64, now: Date) throws(StoreError) -> AssignmentRecomputation {
    try base.recomputeAssignment(runID: runID, now: now)
  }

  func liveTrialIdentities() throws(StoreError) -> [LearningTrialIdentity] {
    try base.liveTrialIdentities()
  }

  func reconcileTrial(
    _ identity: LearningTrialIdentity,
    now: Date
  ) throws(StoreError) -> TrialReconciliationResult {
    try base.reconcileTrial(identity, now: now)
  }

  @discardableResult
  func settleFromLane(runID: Int64, now: Date) throws(StoreError) -> Bool {
    try base.settleFromLane(runID: runID, now: now)
  }

  func freezeCompatibility(runID: Int64, surface: RunSurface) throws(StoreError) {
    try base.freezeCompatibility(runID: runID, surface: surface)
  }

  func compatibility(runID: Int64) throws(StoreError) -> RunCompatibility? {
    try base.compatibility(runID: runID)
  }

  func unsealed(limit: Int) throws(StoreError) -> [Int64] {
    try base.unsealed(limit: limit)
  }

  @discardableResult
  func sealEvidence(runID: Int64, now: Date) throws(StoreError) -> SealOutcome {
    try base.sealEvidence(runID: runID, now: now)
  }

  func evidence(runID: Int64) throws(StoreError) -> SealedEvidence? {
    try base.evidence(runID: runID)
  }

  func prepareReflection(trigger: TriggerIdentity) throws(StoreError) -> ReflectionPreparation? {
    try base.prepareReflection(trigger: trigger)
  }

  func claimOperation(
    _ key: LearningOperationKey,
    now: Date
  ) throws(StoreError) -> ClaimedOperation? {
    try base.claimOperation(key, now: now)
  }

  func finishOperation(_ result: LearningOperationResult, now: Date) throws(StoreError) -> Bool {
    try base.finishOperation(result, now: now)
  }

  func evaluation(runID: Int64) throws(StoreError) -> LearningEvaluation? {
    try base.evaluation(runID: runID)
  }

  func candidateArtifact(digest: CandidateDigest) throws(StoreError) -> CandidateArtifact? {
    try base.candidateArtifact(digest: digest)
  }

  @discardableResult
  func reconcileOperationsAtBoot(now: Date) throws(StoreError) -> OperationReconciliation {
    if failBootReconciliation {
      throw .unexpected("injected operation reconciliation failure")
    }
    return try base.reconcileOperationsAtBoot(now: now)
  }
}
