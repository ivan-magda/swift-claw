import ClawCore
import Foundation
import Testing

@testable import ClawData

/// The four transactions that decide whether one logical inference is paid for exactly once: the
/// durable claim, the single authorize-and-start, the result commit, and the boot pass that has to
/// tell "a call may have gone out" from "durable state proves it did not".
@Suite
struct OperationLifecycleTests {
  @Test
  func twoWorkersCannotBothPassTheBudgetGate() async throws {
    // given — headroom for exactly one learning call
    let env = try BoundRunEnvironment.make()
    let oneCallCostUSD = 0.10
    let claims = [try env.claim(try env.evaluatorKey()), try env.claim(try env.evaluatorKey())]
    // After the claims, never before: each one seals a settled run, and that run's own spend is
    // in the same proactive pool the cap is drawn from.
    let capUSD = try env.proactiveSpentUSD() + oneCallCostUSD
    let authorizations = claims.map { claim in
      env.authorization(for: claim, estimatedCostUSD: oneCallCostUSD, proactiveCapUSD: capUSD)
    }
    let learning = env.learning
    let now = env.now

    // when — both authorize concurrently
    let outcomes = try await withThrowingTaskGroup(of: AuthorizeOutcome.self) { group in
      for authorization in authorizations {
        group.addTask {
          try learning.authorizeAndStartOperation(authorization, now: now)
        }
      }
      var collected: [AuthorizeOutcome] = []
      for try await outcome in group {
        collected.append(outcome)
      }
      return collected
    }

    // then — exactly one reaches started; the other is a terminal no-call
    #expect(
      outcomes.filter { outcome in
        outcome == .started
      }.count == 1
    )
    #expect(outcomes.contains(.deniedNoCall(.budgetDenied)))
  }

  @Test
  func bootReconcilesStartedAndClaimedDifferently() throws {
    // given — a prior process left one operation started and one merely claimed
    let env = try BoundRunEnvironment.make()
    let startedKey = try env.evaluatorKey()
    let started = try env.startedOperation(startedKey)
    let claimed = try env.claim(try env.evaluatorKey())

    // when
    let result = try env.learning.reconcileOperationsAtBoot(now: env.now)

    // then — a started attempt is ambiguous at the network boundary; a claimed one provably is not
    #expect(result.interrupted == 1)
    #expect(result.returnedToClaimable == 1)
    #expect(try env.operationState(started.id) == .interruptedUnknown)
    #expect(try env.operationState(claimed.id) == .pending)

    // when — a later worker claims the interrupted operation's key again
    let retry = try env.claim(startedKey)

    // then — a new generation, an explicit supersedes edge, and never the paid call id
    #expect(retry.attemptGeneration == 2)
    #expect(retry.supersedes == started.id)
    #expect(try env.providerCallID(retry.id) == nil)
    #expect(try env.providerCallID(started.id) != nil)
  }
}
