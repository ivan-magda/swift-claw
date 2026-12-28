import ClawCore
import ClawData
import ClawTestSupport
import Foundation
import Logging
import Testing

@testable import ClawGateway

@Suite
struct LearningWorkflowTests {
  static let negative =
    #"{"schema_version":1,"outcome":"reusable_issue","issue_codes":["material.missed"]}"#

  @Test
  func failedBootReconciliationNeverDispatches() async throws {
    // given
    let env = try EvaluationRunEnvironment.make(reply: EvaluationRunEnvironment.noIssueReply)
    env.authorizing.failBootReconciliation = true
    let service = Self.service(env, bootStore: env.authorizing)
    // when
    await service.reconcileAtBoot(now: env.now)
    await service.advance(runID: env.runID)
    await service.sweep(now: env.now)
    // then
    #expect(await env.provider.requests.isEmpty)
    #expect(try env.learning.evaluation(runID: env.runID) == nil)
    // when
    env.authorizing.failBootReconciliation = false
    await service.sweep(now: env.now)
    // then
    #expect(try env.learning.evaluation(runID: env.runID)?.outcome == .noIssue)
    #expect(await env.provider.requests.count == 1)
  }
}

// MARK: - Workflow Service Fixtures

private extension LearningWorkflowTests {
  static func service(
    _ env: EvaluationRunEnvironment,
    bootStore: (any ScheduledLearningStore)? = nil
  ) -> ScheduledLearningService {
    let workflow = LearningWorkflow(
      store: env.learning,
      jobs: env.jobs,
      runner: env.runner,
      notices: LearningNotices(learning: env.learning, signal: OutboxSignal()),
      redactor: SecretRedactor(secretValues: []),
      logger: TestLog.silent
    )
    return ScheduledLearningService(
      store: bootStore ?? env.learning,
      workflow: workflow,
      now: {
        env.now
      },
      logger: TestLog.silent
    )
  }
}

extension LearningWorkflowTests {
  @Test
  func concurrentAdvancesClaimOneInference() async throws {
    // given
    let entered = AsyncGate()
    let release = AsyncGate()
    defer { release.open() }
    let env = try EvaluationRunEnvironment.make(
      reply: EvaluationRunEnvironment.noIssueReply,
      beforeResponse: {
        entered.open()
        await release.wait()
      }
    )
    let service = Self.service(env)
    // when
    let first = Task {
      await service.advance(runID: env.runID)
    }
    await entered.wait()
    await service.advance(runID: env.runID)
    #expect(await env.provider.requests.count == 1)
    release.open()
    await first.value
    // then
    #expect(try env.learning.evaluation(runID: env.runID)?.outcome == .noIssue)
    #expect(await env.provider.requests.count == 1)
  }

  @Test
  func realEditReplyCreatesUnapprovedSuccessorAndRealApprovalAdmitsIt() async throws {
    // given
    let env = try EvaluationRunEnvironment.make(
      reply: Self.negative,
      followingReplies: [Self.negative, ReflectionRunEnvironment.candidateReply],
      repeatable: true
    )
    let service = Self.service(env)
    await service.advance(runID: env.runID)
    await service.advance(runID: try env.settledBoundRun())
    let original = try #require(try env.learning.openTrial(jobID: env.jobID))
    let target = try #require(try env.candidateTargets().first)
    let router = try env.workflowRouter(service: service)
    // when
    _ = await router.handle(rawUpdate: env.callback(target: target, action: .candidateEdit, id: 1))
    _ = await router.handle(
      rawUpdate: textUpdate(
        id: 2,
        from: EvaluationRunEnvironment.chatID,
        text: #"{"lessons":["Report price changes only."]}"#
      )
    )
    await service.waitForPendingWork()
    await service.sweep(now: env.now)
    // then
    #expect(try env.learning.openTrial(jobID: env.jobID) == nil)
    #expect(await env.provider.requests.count == 3)
    let successorTarget = try #require(
      try env.candidateTargets().first {
        $0.subjectDigest != original.candidateDigest.rawValue
      }
    )
    #expect(successorTarget.allowedActions.contains(.candidateApprove))
    let successor = try #require(
      try env.learning.candidateArtifact(
        digest: CandidateDigest(rawValue: successorTarget.subjectDigest)
      )
    )
    #expect(successor.manifest.origin == .ownerEdit)
    #expect(successor.manifest.predecessorCandidate == original.candidateDigest)
    // when
    _ = await router.handle(
      rawUpdate: env.callback(target: successorTarget, action: .candidateApprove, id: 3)
    )
    await service.waitForPendingWork()
    // then
    let approved = try #require(try env.learning.openTrial(jobID: env.jobID))
    #expect(approved.candidateDigest != successor.digest)
    #expect(approved.replacementDigest == successor.replacement.digest)
    #expect(await env.provider.requests.count == 3)
  }

  @Test
  func realRollbackTapRestoresRetainedBase() async throws {
    // given
    let env = try EvaluationRunEnvironment.make(
      reply: Self.negative,
      followingReplies: [
        Self.negative,
        ReflectionRunEnvironment.candidateReply,
        EvaluationRunEnvironment.noIssueReply,
        EvaluationRunEnvironment.noIssueReply,
      ],
      repeatable: true
    )
    let service = Self.service(env)
    await service.advance(runID: env.runID)
    await service.advance(runID: try env.settledBoundRun())
    await service.advance(runID: try env.settledBoundRun())
    await service.advance(runID: try env.settledBoundRun())
    let promotion = try #require(try env.learning.currentPromotion(jobID: env.jobID))
    let router = try env.workflowRouter(service: service)
    _ = await router.handle(
      rawUpdate: textUpdate(
        id: 10,
        from: EvaluationRunEnvironment.chatID,
        text: "/learning \(env.jobID)"
      )
    )
    let target = try #require(try env.promotionTarget())
    // when
    _ = await router.handle(
      rawUpdate: env.callback(target: target, action: .promotionRollback, id: 11)
    )
    await service.waitForPendingWork()
    // then
    #expect(
      try env.learning.learningState(jobID: env.jobID)?.stableDigest == promotion.inputs.baseDigest
    )
    #expect(try env.learning.currentPromotion(jobID: env.jobID) == nil)
  }
}
