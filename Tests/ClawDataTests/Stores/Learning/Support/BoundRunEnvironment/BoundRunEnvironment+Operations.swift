import ClawCore
import Foundation
import GRDB

@testable import ClawData

/// The operation-lifecycle suite's shapes: sealed evidence to claim against, the authorization a
/// worker presents just before the network, and the raw `learning_operations` columns the store
/// writes — read back as columns, so a state or reservation the store never wrote is visible
/// rather than papered over by a typed accessor.
extension BoundRunEnvironment {
  /// The evaluator's own versions are the caller's policy — the store only folds them into the key
  /// digest — so the fixture pins one triple and varies it nowhere.
  static let evaluatorPromptVersion = 1
  static let evaluatorSchemaVersion = 1
  static let evaluatorRubricVersion = 1
  /// Enough headroom that a test not about the breaker never trips it.
  static let unboundedProactiveCapUSD = 1_000.0
  /// Deliberately not the route `authorization` configures: a commit that stamped the configured
  /// route in place of the served one would be indistinguishable otherwise.
  static let evaluatorServedRoute = "openai-compatible/fallback-model"

  struct LearningUsageRow: Equatable {
    let providerCallID: String
    let jobID: Int64?
    let runID: Int64?
    let costUSD: Double
    let tokens: Int
  }

  var usage: UsageStoreGRDB {
    UsageStoreGRDB(writer: queue)
  }

  /// One completed bound run, sealed as evidence the evaluator is allowed to read.
  func sealedEvidence() throws -> SealedEvidence {
    let runID = try settledBoundRun()
    _ = try learning.sealEvidence(runID: runID, now: now)
    return try sealed(runID: runID)
  }

  func evaluatorKey(for evidence: SealedEvidence) -> LearningOperationKey {
    LearningOperationKey(
      jobID: evidence.jobID,
      epoch: evidence.epoch,
      phase: .evaluator,
      sourceDigest: evidence.digest.rawValue,
      promptVersion: Self.evaluatorPromptVersion,
      schemaVersion: Self.evaluatorSchemaVersion,
      rubricVersion: Self.evaluatorRubricVersion
    )
  }

  func evaluatorKey() throws -> LearningOperationKey {
    evaluatorKey(for: try sealedEvidence())
  }

  func claim(_ key: LearningOperationKey) throws -> ClaimedOperation {
    guard let claim = try learning.claimOperation(key, now: now) else {
      throw StoreError.unexpected("key \(key.digest.rawValue) refused to claim")
    }
    return claim
  }

  func authorization(
    for claim: ClaimedOperation,
    carrier: CarrierAuthorization? = nil,
    estimatedCostUSD: Double = 0.01,
    proactiveCapUSD: Double = BoundRunEnvironment.unboundedProactiveCapUSD,
    providerCallID: ProviderCallID = UUIDProviderCallIDGenerator().next()
  ) -> LearningAuthorization {
    LearningAuthorization(
      operationID: claim.id,
      carrier: carrier ?? permittedCarrier(for: claim),
      estimatedTokens: 1_000,
      estimatedCostUSD: estimatedCostUSD,
      configuredRoute: "openai-compatible/test-model",
      providerCallID: providerCallID,
      budget: gate(proactiveCapUSD: proactiveCapUSD)
    )
  }

  func permittedCarrier(for claim: ClaimedOperation) -> CarrierAuthorization {
    CarrierAuthorization(
      sourceDigest: claim.key.sourceDigest,
      digest: CarrierDigest(rawValue: "carrier-\(claim.id.rawValue)"),
      isPermitted: true
    )
  }

  /// An operation carried all the way to `started`: claimed, then authorized against a cap no
  /// test-sized estimate can reach.
  func startedOperation(_ key: LearningOperationKey) throws -> ClaimedOperation {
    let claim = try claim(key)
    let outcome = try learning.authorizeAndStartOperation(authorization(for: claim), now: now)
    guard outcome == .started else {
      throw StoreError.unexpected("operation \(claim.id.rawValue) did not start: \(outcome)")
    }
    return claim
  }

  func result(
    for id: LearningOperationID,
    failure: LearningOperationFailure? = nil,
    costUSD: Double = 0.25,
    evaluation: LearningEvaluation? = nil
  ) -> LearningOperationResult {
    let product: LearningOperationProduct
    if let failure {
      product = .failure(failure)
    } else if let evaluation {
      product = .evaluation(evaluation)
    } else {
      product = .evaluation(verdict(outcome: .noIssue, issueCodes: []))
    }
    return LearningOperationResult(
      operationID: id,
      usage: LearningCallUsage(
        model: "openai-compatible/test-model",
        promptTokens: 900,
        completionTokens: 100,
        costUSD: costUSD,
        costSource: .providerReturned,
        isEstimated: false
      ),
      product: product
    )
  }

  /// A verdict served by a route other than the one the operation was authorized to start on, so
  /// the served route the commit stamps is distinguishable from the configured one it holds.
  func verdict(
    outcome: EvaluatorOutcome = .reusableIssue,
    issueCodes: [String] = ["missed_price_change", "empty_answer"]
  ) -> LearningEvaluation {
    LearningEvaluation(
      outcome: outcome,
      issueCodes: issueCodes,
      evaluator: EvaluatorSurface(
        route: Self.evaluatorServedRoute,
        promptVersion: Self.evaluatorPromptVersion,
        schemaVersion: Self.evaluatorSchemaVersion,
        rubricVersion: Self.evaluatorRubricVersion
      )
    )
  }

  func gate(proactiveCapUSD: Double) -> BudgetGate {
    let base = RunBudget.default
    return BudgetGate(
      budget: RunBudget(
        maxInputTokens: base.maxInputTokens,
        maxOutputTokens: base.maxOutputTokens,
        wallClockDeadlineSeconds: base.wallClockDeadlineSeconds,
        retryBudget: base.retryBudget,
        perRunUSD: base.perRunUSD,
        perDayUSD: base.perDayUSD,
        proactivePerDayUSD: proactiveCapUSD,
        referenceUSDPerToken: base.referenceUSDPerToken
      )
    )
  }

  func proactiveSpentUSD() throws -> Double {
    try usage.todayTokensAndCost(origins: RunOrigin.proactiveOrigins, now: now).costUSD
  }
}

// MARK: - Operation Columns

extension BoundRunEnvironment {
  func operationState(_ id: LearningOperationID) throws -> LearningOperationState? {
    try queue.read { db in
      let raw = try String.fetchOne(
        db,
        sql: "SELECT state FROM learning_operations WHERE operation_id = ?",
        arguments: [id.rawValue]
      )
      return raw.flatMap(LearningOperationState.init(rawValue:))
    }
  }

  func providerCallID(_ id: LearningOperationID) throws -> String? {
    try queue.read { db in
      try String.fetchOne(
        db,
        sql: "SELECT provider_call_id FROM learning_operations WHERE operation_id = ?",
        arguments: [id.rawValue]
      )
    }
  }

  func learningUsage(operationID: LearningOperationID) throws -> [LearningUsageRow] {
    try queue.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT provider_call_id, learning_job_id, run_id, cost_usd,
            prompt_tokens + completion_tokens AS tokens
          FROM provider_usage WHERE learning_operation_id = ? ORDER BY id
          """,
        arguments: [operationID.rawValue]
      ).map { row in
        LearningUsageRow(
          providerCallID: row["provider_call_id"],
          jobID: row["learning_job_id"],
          runID: row["run_id"],
          costUSD: row["cost_usd"],
          tokens: row["tokens"]
        )
      }
    }
  }
}

// MARK: - Sealing Plumbing

private extension BoundRunEnvironment {
  func sealed(runID: Int64) throws -> SealedEvidence {
    guard let evidence = try learning.evidence(runID: runID) else {
      throw StoreError.unexpected("run \(runID) sealed no evidence")
    }
    return evidence
  }
}
