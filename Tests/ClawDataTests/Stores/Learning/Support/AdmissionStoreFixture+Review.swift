import ClawCore
import Foundation
import GRDB
import Testing

enum ReviewCarrierMutation: CaseIterable, Sendable {
  case wrongPassedCandidate
  case wrongCandidateAction
  case wrongCandidateSubject
  case wrongSubjectKind
  case swappedEvaluations
  case extraTarget
  case wrongTargetJob
  case wrongTargetEpoch
  case duplicateNonce
  case emptyNonce
  case delimiterNonce
  case wrongExpiry
  case wrongOwner
  case wrongChat
  case wrongChunkSubject
  case wrongChunkOrdinal
  case wrongChunkChat
  case wrongChunkHash
  case emptyChunk
  case nonfinalMarkup
  case missingFinalMarkup
  case invalidFinalMarkup
}

extension AdmissionStoreFixture {
  func mutate(
    _ review: CandidateReviewNotice,
    mutation: ReviewCarrierMutation
  ) -> CandidateReviewNotice {
    var targets = review.targets
    var chunks = review.chunks
    switch mutation {
    case .wrongPassedCandidate:
      return CandidateReviewNotice(
        candidateDigest: CandidateDigest(rawValue: "another-candidate"),
        state: review.state,
        subjectDigest: review.subjectDigest,
        targets: targets,
        chunks: chunks
      )
    case .wrongCandidateAction:
      targets[0] = replacing(targets[0], action: .candidateApprove)
    case .wrongCandidateSubject:
      targets[0] = replacing(targets[0], subjectDigest: "another-candidate")
    case .wrongSubjectKind:
      targets[0] = replacing(targets[0], subjectKind: .evaluation)
    case .swappedEvaluations:
      targets.swapAt(1, 2)
    case .extraTarget:
      targets.append(
        replacing(targets[1], nonce: "extra-target", subjectDigest: "extra-evaluation")
      )
    case .wrongTargetJob:
      targets[0] = replacing(targets[0], jobID: targets[0].jobID + 1)
    case .wrongTargetEpoch:
      targets[0] = replacing(targets[0], epoch: LearningEpoch(99))
    case .duplicateNonce:
      targets[1] = replacing(targets[1], nonce: targets[0].nonce)
    case .emptyNonce:
      targets[0] = replacing(targets[0], nonce: "")
    case .delimiterNonce:
      let validNonce = targets[0].nonce
      let delimiterNonce = "nonce:with-delimiter"
      targets[0] = replacing(targets[0], nonce: delimiterNonce)
      let markup = chunks[0].replyMarkup?.replacingOccurrences(of: validNonce, with: delimiterNonce)
      chunks[0] = replacing(chunks[0], replyMarkup: markup)
    case .wrongExpiry:
      targets[0] = replacing(targets[0], expiresAt: targets[0].expiresAt.addingTimeInterval(1))
    case .wrongOwner:
      targets[0] = replacing(targets[0], ownerUserID: 999)
    case .wrongChat:
      targets[0] = replacing(targets[0], chatID: 999)
    case .wrongChunkSubject:
      chunks[0] = replacing(
        chunks[0],
        subjectDigest: "another-review",
        replyMarkup: chunks[0].replyMarkup
      )
    case .wrongChunkOrdinal:
      chunks[0] = replacing(chunks[0], ordinal: 1, replyMarkup: chunks[0].replyMarkup)
    case .wrongChunkChat:
      chunks[0] = replacing(
        chunks[0],
        chatID: chunks[0].chatID + 1,
        replyMarkup: chunks[0].replyMarkup
      )
    case .wrongChunkHash:
      chunks[0] = replacing(
        chunks[0],
        payloadHash: "wrong-hash",
        replyMarkup: chunks[0].replyMarkup
      )
    case .emptyChunk:
      chunks[0] = replacing(
        chunks[0],
        payload: "",
        payloadHash: ContentHash.fnv1a(""),
        replyMarkup: chunks[0].replyMarkup
      )
    case .nonfinalMarkup:
      let markup = chunks[0].replyMarkup
      chunks = [
        replacing(chunks[0], replyMarkup: markup),
        replacing(chunks[0], ordinal: 1, replyMarkup: markup),
      ]
    case .missingFinalMarkup:
      chunks[0] = replacing(chunks[0], replyMarkup: nil)
    case .invalidFinalMarkup:
      chunks[0] = replacing(chunks[0], replyMarkup: "{}")
    }
    return CandidateReviewNotice(
      candidateDigest: review.candidateDigest,
      state: review.state,
      subjectDigest: review.subjectDigest,
      targets: targets,
      chunks: chunks
    )
  }
}

// MARK: - Review Mutation Helpers

private extension AdmissionStoreFixture {
  func replacing(
    _ target: NewFeedbackTarget,
    nonce: String? = nil,
    jobID: Int64? = nil,
    epoch: LearningEpoch? = nil,
    subjectKind: FeedbackSubjectKind? = nil,
    subjectDigest: String? = nil,
    action: OwnerSignal? = nil,
    ownerUserID: Int64? = nil,
    chatID: Int64? = nil,
    expiresAt: Date? = nil
  ) -> NewFeedbackTarget {
    NewFeedbackTarget(
      nonce: nonce ?? target.nonce,
      jobID: jobID ?? target.jobID,
      epoch: epoch ?? target.epoch,
      subjectKind: subjectKind ?? target.subjectKind,
      subjectDigest: subjectDigest ?? target.subjectDigest,
      allowedActions: action.map {
        [$0]
      } ?? target.allowedActions,
      ownerUserID: ownerUserID ?? target.ownerUserID,
      chatID: chatID ?? target.chatID,
      expiresAt: expiresAt ?? target.expiresAt
    )
  }

  func replacing(
    _ chunk: LearningNoticeChunk,
    subjectDigest: String? = nil,
    ordinal: Int? = nil,
    chatID: Int64? = nil,
    payload: String? = nil,
    payloadHash: String? = nil,
    replyMarkup: String?
  ) -> LearningNoticeChunk {
    LearningNoticeChunk(
      subjectDigest: subjectDigest ?? chunk.subjectDigest,
      ordinal: ordinal ?? chunk.ordinal,
      chatID: chatID ?? chunk.chatID,
      payload: payload ?? chunk.payload,
      payloadHash: payloadHash ?? chunk.payloadHash,
      replyMarkup: replyMarkup
    )
  }
}
