---
name: test-selection
description: Decide whether swift-claw needs a permanent test, review a test diff for redundant cases, prune a suite, or recover a deleted regression check.
---

# Select tests for swift-claw

Read [the project rubric](../../../docs/TESTING.md). Default to no new test.

1. Trace the input from the router, composed daemon, CLI, store or peer. State the
   consequence if the implementation is wrong. Stop if it falls outside §1 or matches §2.
2. Find the nearest check with `swift test list` and inspect its assertions. Include
   parameter rows, acceptance tests and [shared fixtures](../../../Sources/ClawTestSupport).
   Name one realistic production fault it would miss. If none remains, explain why
   the existing check suffices.
3. Extend a scenario before adding one. Exercise a real boundary for an integration gap.
   Show the focused check failing on the unfixed code or a single isolated mutation,
   then passing on the clean code. Keep evidence in the review, outside test comments.

For a prune, propose the removal list first. Compare recent failures with the introducing
commits. Separate infrastructure failures, expected red runs, contract changes and real
regressions. Compare the [time budgets](../../../docs/TESTING.md#5-time-budgets) and check
the same serious faults before and after. Report any loss of protection and repair it
where the risk qualifies. Retain the named CI and release suites.

If a deleted scenario would have caught a real incident, use [the recovery steps](../../../docs/TESTING.md#9-recover-a-deleted-test).
Finish the intent and redundancy review and run the [project checks](../../../CLAUDE.md#verification).
