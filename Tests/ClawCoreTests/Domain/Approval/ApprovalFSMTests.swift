import Testing

@testable import ClawCore

@Suite
struct ApprovalFSMTests {
  @Test
  func illegalTransitionsHaveNoDefaultArm() {
    // given — every remaining state×event cell: resolved rows never move again
    let illegal: [(state: ApprovalState, event: ApprovalEvent)] = [
      (.approved, .approve),
      (.approved, .reject),
      (.approved, .expire),
      (.rejected, .approve),
      (.rejected, .reject),
      (.rejected, .expire),
      (.expired, .approve),
      (.expired, .reject),
      (.expired, .expire),
    ]

    for transition in illegal {
      // when
      let next = ApprovalFSM.reduce(state: transition.state, on: transition.event)

      // then
      #expect(next == nil)
    }
  }
}
