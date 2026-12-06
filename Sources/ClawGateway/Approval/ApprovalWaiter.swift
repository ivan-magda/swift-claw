import ClawAgent
import ClawCore
import Foundation
import Logging

/// The single execution locus: the parked task that turns a coordinator resolution signal into
/// the approve resume or the deny finalization. Resolvers (callback handler, ticker, command
/// path) only CAS the durable row and `signal` the coordinator; the waiter — always running on
/// the session lane via the registry's `enqueue`, at suspend time and boot re-park — performs the
/// observation update, run transition, owner notice, and button disarm.
///
/// Conforms to the `ApprovalParking` seam (which refines `Sendable`) so `TurnRunner` can
/// hold it as `parker`; the `park` signature is exactly the protocol requirement.
public final class ApprovalWaiter: ApprovalParking {
  private let approvals: any ApprovalStore
  private let runs: any RunStore
  private let presentations: TurnPresentationRegistry?

  private let coordinator: ApprovalCoordinator
  private let executor: any ApprovedActionExecuting
  private let turns: any TurnDispatching

  private let delivery: any MessageDelivery
  private let callbacks: any CallbackResponding
  private let typing: any TypingIndicator

  private let clock: any Clock<Duration>
  private let currentPolicyVersion: @Sendable () throws -> String
  private let now: @Sendable () -> Date

  private let logger: Logger

  public init(
    approvals: any ApprovalStore,
    runs: any RunStore,
    coordinator: ApprovalCoordinator,
    executor: any ApprovedActionExecuting,
    turns: any TurnDispatching,
    delivery: any MessageDelivery,
    callbacks: any CallbackResponding,
    typing: any TypingIndicator,
    clock: any Clock<Duration>,
    currentPolicyVersion: @escaping @Sendable () throws -> String,
    now: @escaping @Sendable () -> Date,
    presentations: TurnPresentationRegistry? = nil,
    logger: Logger
  ) {
    self.approvals = approvals
    self.runs = runs
    self.presentations = presentations

    self.coordinator = coordinator
    self.executor = executor
    self.turns = turns

    self.delivery = delivery
    self.callbacks = callbacks
    self.typing = typing

    self.clock = clock
    self.currentPolicyVersion = currentPolicyVersion
    self.now = now

    self.logger = logger
  }

  /// Awaits the coordinator resolution (buffered if it already landed), then runs the resume/deny
  /// steps. `revalidatePolicyOnApprove` is true ONLY for the boot crash-window re-park.
  public func park(
    approvalID: Int64,
    runID: Int64,
    sessionID: Int64,
    chatID _: Int64,
    revalidatePolicyOnApprove: Bool
  ) async {
    let signal = await coordinator.awaitResolution(approvalID: approvalID)
    guard let signal else {
      // Cancelled while parked (graceful shutdown / lane cancel) with no resolution: exit cleanly.
      // The durable approval row is untouched; the boot re-park rebuilds the hold on restart.
      await presentations?.close(runID: runID)
      logger.debug("approval \(approvalID) park cancelled before resolution; exiting cleanly")
      return
    }

    switch signal {
    case .approved:
      await resolveApproved(
        approvalID: approvalID,
        runID: runID,
        sessionID: sessionID,
        revalidatePolicyOnApprove: revalidatePolicyOnApprove
      )
    case .denied(let decision):
      guard let approval = loadApproval(approvalID) else {
        // The nonce is never consumed, so a nil row means a resolver already drove the run
        // terminal; the durable state is settled and the lane is free.
        await presentations?.close(runID: runID)
        logger.debug("approval \(approvalID) absent at deny resume; nothing to finalize")
        return
      }
      await resolveDenied(approval: approval, decision: decision)
    }
    await presentations?.close(runID: runID)
  }
}

// MARK: - Approve Resume

private extension ApprovalWaiter {
  func resolveApproved(
    approvalID: Int64,
    runID: Int64,
    sessionID: Int64,
    revalidatePolicyOnApprove: Bool
  ) async {
    guard let approval = loadApproval(approvalID), approval.state == .approved else {
      logger.warning("approval \(approvalID) was not APPROVED at resume; skipping")
      return
    }

    // Disarm on decision, not after execution: the approve CAS already made re-taps no-ops, and
    // a keyboard that outlives a tens-of-seconds run reads as an unacknowledged tap.
    await disarm(approval)

    guard let target = deliveryTarget(for: approval) else {
      return
    }

    if revalidatePolicyOnApprove, policyStillMatches(approval) == false {
      await failOnStalePolicy(approval, target: target)
      return
    }

    let commit = await execute(approval, target: target)
    switch commit {
    case .ignored:
      // A duplicate signal already resumed the run; do not run the continuation twice.
      logger.debug("approved resume for run \(runID) was a no-op (duplicate signal)")
      return
    case .runNotResumable:
      // `/stop`//`new` drove the run terminal after the approve CAS: nothing executed, the claim
      // txn resolved the observation, and the command already acked the owner — nothing to do.
      logger.debug("approved action for run \(runID) skipped; the run was cancelled first")
      return
    case .storeFailed:
      // The pre-execution claim threw at the store seam — nothing ran. Leave the run
      // AWAITING_APPROVAL so the boot crash-window path (APPROVED row + AWAITING run)
      // recovers it, and tell the owner instead of going silent. Never args/content in this log.
      logger.error(
        """
        approved claim store-failed (tool \(approval.tool), approval \(approval.id)); \
        run left AWAITING_APPROVAL for boot recovery
        """
      )
      await presentations?.close(runID: runID)
      await notifyParticipant(target: target, text: Self.storeFailureNotice)
      return
    case .recordFailed:
      // The action EXECUTED but its result could not be recorded. Never promise a retry — the
      // side effect already happened; the claimed RUNNING run settles via the boot orphan sweep.
      logger.error(
        """
        approved result record-failed (tool \(approval.tool), approval \(approval.id)); \
        run left RUNNING for the boot orphan sweep
        """
      )
      await presentations?.close(runID: runID)
      await notifyParticipant(target: target, text: Self.recordFailureNotice)
      return
    case .committed:
      break
    }

    await turns.resume(
      runID: runID,
      sessionID: sessionID,
      chatID: target.chatID,
      contextBoundMessageID: approval.observationMessageID
    )
  }

  func execute(_ approval: Approval, target: DeliveryTarget) async -> ApprovedCommitOutcome {
    if let progress = await approvalProgress(approval) {
      return await executor.executeApproved(approval, progress: progress)
    }
    return await withTypingPulse(
      chatID: target.chatID,
      messageThreadID: target.messageThreadID,
      indicator: typing,
      clock: clock
    ) {
      await executor.executeApproved(approval)
    }
  }

  func policyStillMatches(_ approval: Approval) -> Bool {
    do {
      return try currentPolicyVersion() == approval.policyVersion
    } catch {
      logger.error("policy recompute failed at resume for run \(approval.runID): \(error)")
      return false  // fail closed
    }
  }

  func failOnStalePolicy(_ approval: Approval, target: DeliveryTarget) async {
    await presentations?.close(runID: approval.runID)
    do {
      _ = try runs.failRunStalePolicy(
        runID: approval.runID,
        sessionID: approval.sessionID,
        observationMessageID: approval.observationMessageID,
        observationContent: Self.deniedObservationContent(for: .stalePolicy),
        now: now()
      )
    } catch {
      logger.error("failRunStalePolicy failed for run \(approval.runID): \(error)")
    }
    await notifyParticipant(target: target, text: Self.stalePolicyNotice)
  }
}

// MARK: - Deny Half

extension ApprovalWaiter {
  /// The deny/cancel/expiry half: the resolver (callback handler, ticker, `/stop`//`new`, or
  /// boot sweep) has ALREADY CAS'd the row and signalled the coordinator (the audit rode that
  /// CAS). The waiter — the single execution locus — now (1) fills the placeholder
  /// observation in place so history never holds a dangling tool_call, (2) drives the run to its
  /// terminal state, (3) sends the plain-language owner notice for a reject/expiry (the `/stop`//
  /// `new` command already acked the owner), and (4) disarms the buttons. Steps 3–4 are best-effort
  /// transport over already-committed durable state — a transport failure must not strand the lane.
  func resolveDenied(approval: Approval, decision: ApprovalDecision) async {
    await presentations?.close(runID: approval.runID)
    let cancel: CancelReason? =
      switch decision {
      case .cancelled:
        .cancelled
      case .superseded:
        .superseded
      case .rejected, .expired, .stalePolicy:
        nil
      }

    do {
      _ = try runs.resolveDeniedObservation(
        runID: approval.runID,
        observationMessageID: approval.observationMessageID,
        content: Self.deniedObservationContent(for: decision),
        cancel: cancel,
        now: now()
      )
    } catch {
      logger.error("approval \(approval.id) deny-observation commit failed: \(error)")
    }

    if cancel == nil, let target = deliveryTarget(for: approval) {
      await notifyParticipant(target: target, text: Self.ownerNotice(for: decision))
    }

    await disarm(approval)
  }
}

// MARK: - Deny Copy

extension ApprovalWaiter {
  /// The synthetic tool-observation content — what the model sees for the un-run call, so
  /// the next assembly explains the missing result instead of exposing a dangling proposal.
  static func deniedObservationContent(for decision: ApprovalDecision) -> String {
    switch decision {
    case .rejected:
      "This action was declined."
    case .expired:
      "The approval expired before anyone responded."
    case .cancelled:
      "Cancelled by /stop."
    case .superseded:
      "Superseded by /new."
    case .stalePolicy:
      "The approval was voided because the policy changed before it ran."
    }
  }

  /// The plain-language owner DM for a reject/expiry. Cancel/supersede are covered by the
  /// `/stop`//`new` command ack, so no notice is sent for those.
  static func ownerNotice(for decision: ApprovalDecision) -> String {
    switch decision {
    case .expired:
      "That approval expired, so I didn't run the action."
    case .stalePolicy:
      "I didn't run that action — the configuration changed after I asked."
    case .rejected, .cancelled, .superseded:
      "Understood — I won't run that action."
    }
  }
}

// MARK: - Shared Side Effects

private extension ApprovalWaiter {
  static let stalePolicyNotice = """
    My instructions or tools changed since you were asked, \
    so I can't run that now — please re-run.
    """

  static let storeFailureNotice =
    "The approved action could not be recorded; it will be retried after a restart."

  static let recordFailureNotice =
    "The approved action ran, but I couldn't record its result; a restart will settle things."

  func loadApproval(_ id: Int64) -> Approval? {
    do {
      return try approvals.approval(id: id)
    } catch {
      logger.error("approval \(id) load failed: \(error)")
      return nil
    }
  }

  func deliveryTarget(for approval: Approval) -> DeliveryTarget? {
    do {
      let context = try runs.executionContext(
        runID: approval.runID,
        fallbackChatID: approval.ownerUserID
      )
      guard let context,
            context.sessionID == approval.sessionID,
            context.deliveryTarget.chatID == approval.ownerUserID
      else {
        logger.error("approval \(approval.id) has no matching durable destination")
        return nil
      }
      return context.deliveryTarget
    } catch {
      logger.error("approval \(approval.id) destination could not be restored")
      return nil
    }
  }

  func notifyParticipant(target: DeliveryTarget, text: String) async {
    let lease = await presentations?.beginDelivery(to: target)
    _ = try? await delivery.sendMessage(to: target, text: text)
    if let lease {
      await presentations?.endDelivery(lease)
    }
  }

  func disarm(_ approval: Approval) async {
    guard let promptMessageID = approval.promptMessageID else {
      return
    }

    // Stop can cancel the waiter before or during this edit. Give the request its own task
    // and join it so the draft Stop acknowledgement waits for keyboard cleanup.
    let edit = Task { [callbacks] in
      try await callbacks.editMessageReplyMarkup(
        chatID: approval.ownerUserID,
        messageID: promptMessageID,
        replyMarkup: nil
      )
    }
    try? await edit.value
  }
}

// MARK: - Approval Presentation

private extension ApprovalWaiter {
  func approvalProgress(_ approval: Approval) async -> ToolProgressReporter? {
    guard let presentations else {
      return nil
    }

    let execution = try? runs.executionContext(
      runID: approval.runID,
      fallbackChatID: approval.ownerUserID
    )
    guard let execution else {
      return nil
    }

    _ = await presentations.begin(
      scope: TurnScope(
        runID: approval.runID,
        sessionID: execution.sessionID,
        chatID: execution.deliveryTarget.chatID,
        threadID: execution.deliveryTarget.messageThreadID,
        mode: execution.mode,
        origin: execution.origin,
        requesterUserID: execution.requesterUserID
      ),
      resumed: true
    )

    return await presentations.approvalProgress(
      runID: approval.runID,
      toolCallID: approval.toolCallID
    )
  }
}
