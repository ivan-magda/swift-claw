# Testing swift-claw

These rules govern the tests. [ARCHITECTURE.md](ARCHITECTURE.md) defines the behavior they
protect. See [LOCAL_DEV.md](LOCAL_DEV.md#tests) for commands and release checks.

## 1. Decide whether to add a test

**Default to no new test.** Start with the failure a user would have to recover from.
Keep a permanent test only if you can reach the failure in production, an existing check
would miss it, and the failure belongs to one of these groups.

| Risk | Example worth keeping |
| --- | --- |
| Lost, repeated or corrupted data or work | A crash between an update claim and its commit loses a message. A replay charges for a call twice. |
| Security or authorization | A forwarded “yes” authorizes a write. A file changes target after approval. |
| Compatibility with existing data, versions or peers | A migration drops old search results. A provider splits a tool call across stream frames. |
| Critical input or routing | A reply lands in the wrong topic. Stop cancels a different run. |
| A rarely exercised configuration with serious consequences | A second occurrence fires at a DST fold. A disabled worker starts paid work on restart. |

Name the smallest plausible production mistake that would cause the failure. Run the closest
existing test against that mistake. If it already fails for the right reason, stop. Otherwise
prefer one more input or assertion in that scenario. Add a separate test only when the
failure needs its own setup or an independent boundary.

A behavior change, a new branch, a bug report or a coverage drop alone creates no obligation
to add a test. A short-lived reproduction can go away after diagnosis. For a change with no
new test, a sentence about the risk or the existing check is enough.

## 2. What never earns a test

- Copy, punctuation, emojis, spacing, presentation order and diagnostic wording in isolation.
  Check the actual recipient, redaction or consent scope when those carry the risk.
- Memberwise initializers, lists of defaults, constants, enum spellings and trivial forwarding
  in isolation. Read a legacy record or exercise the peer when a spelling affects compatibility.
- Compiler guarantees, third-party behavior in isolation, a mock returning its own setup,
  or an expected value computed by the same implementation.
- Private call order, read counts or intermediate states with no observable consequence.
  A repeated charge, a second write or a request sent before authorization is observable.
- Another label, fixture or layer for a fault the suite already catches. Count parameter rows
  and loop iterations when looking for duplicates.
- Unreachable combinations, arbitrary delays, or a test that passes only when the machine is fast.

## 3. Choose the boundary

Trace the real caller. Assert the effect at the cheapest boundary that can expose the fault.
For a lost update, drive the router and inspect the committed row and cursor. For a migration,
seed the last affected schema, run the production migrator and read the original data.
Check rollback or replay when the order of commits matters.

Use literal inputs and independent expectations for stored formats and external protocols.
Use domain values for internal vocabulary. A test should survive moving code between helpers
or renaming a local symbol.

## 4. Fixtures and isolation

Use real SQLite through GRDB, real files under disposable roots and real parsers. Use
`TestDatabase.make()` for isolated copies of the migrated schema. Open the actual database
for migrations, WAL, competing writers and restart tests. Use the app's database configuration
for additional writers unless the failure depends on a different policy.

Use a real API, CLI or loopback socket for a missing integration guarantee. Script remote
peers at the outer boundary. For MCP protocol behavior use the SDK transport pair where
appropriate. Keep ordinary tests offline and independent of personal state, secrets and
installed models. Run the separately gated live checks only in their documented environment.

Reuse [ClawTestSupport](../Sources/ClawTestSupport) and target-local fixtures. A double may
schedule an event or inject a failure. Keep product decisions in production code. Inject
`TestLog.silent` unless the test checks a log boundary. Each test owns its files, tasks,
connections and cleanup, including when an assertion fails.

## 5. Time budgets

Use these as review budgets on a warm local development machine. Measure a quiet baseline
and the change with the same machine, build mode, Swift version and parallelism.

| Scope | Median budget | Measurement |
| --- | ---: | --- |
| Ordinary in-process suite | 0.25 s | Swift Testing suite duration in isolation |
| Suite with real database, file or loopback I/O | 1 s | Swift Testing suite duration in isolation |
| Native Coder integration target | 3 s | Swift Testing target duration |
| Complete offline suite | 12 s | Wall time of `swift test --skip-build`, including discovery |

Build with `swift build --build-tests`. Warm up once, then run `time swift test --skip-build`
five times. Report the median and range. For a suite, add `--filter SuiteName` and use the
suite's own time. Keep build time separate. Check the exit status, test count, skips and
every target summary. Do not add parallel test durations together to estimate wall time.

If a change pushes a suite over budget, measure it alone, eliminate repeated setup and
remove weaker cases. If the cost buys unique protection, explain the measured exception in
the review. These are planning budgets. Never fail a test based on elapsed time, hide slow
cases behind a filter or weaken a safety check to meet them. Live release checks have their
own deadlines in [LOCAL_DEV.md](LOCAL_DEV.md#release-gates--sandbox-code-execution).

## 6. Stability and determinism

Classify a failure before acting on it. Keep the revision, command, environment and failure
reason. Distinguish a failed assertion from a cancelled job, build error or missing runner.

| Evidence | Action |
| --- | --- |
| Same code alternates between pass and fail | Isolate the race, resource contention or environment. Replace unreliable synchronization. |
| Expected red during TDD, a deliberate mutation or incomplete work | Use it as development evidence. Do not count it as a regression the suite detected. |
| An intentional contract change invalidates an expectation | Check the spec. Update the remaining critical assertion or remove an incidental one. |
| A shipped or unintended change causes a reproducible failure | Follow [the recovery procedure](#9-recover-a-deleted-test). |

A successful rerun alone does not explain a failure. Keep uncertain cases unclassified until
there is evidence. If a flaky test protects a unique boundary, repair or replace that check
before deleting it.

### 6.1 Swift Testing / async specifics

- Use Swift Testing with `// given`, `// when`, `// then`. Use `#require` before indexing or
  unwrapping a prerequisite. Keep one behavior area per suite.
- Wait for an emitted event, completion or gate. A sleep, repeated `Task.yield()` or a quiet
  interval cannot establish readiness or the absence of an effect. Check order after joining
  the work. Use a scripted clock for elapsed-time rules.
- Use `AsyncGate.waitUntilOpen()` to bound a missing signal. Release held work on failure
  and join tasks. A watchdog bounds the failure path. A timeout is an incomplete run.
- Keep cooperative threads free. Await NIO binding and shutdown. A no-op sleeper in a
  polling loop can starve the executor. Avoid global executor overrides. `.serialized`
  affects only tests in that suite. Isolate loopback fixtures and close their sockets.

### 6.2 Native integration workload in macOS CI

Keep the complementary `--skip ClawCoderTests` and `--filter ClawCoderTests` invocations
together. CI separates native processes and Git fixtures to limit contention. A local
`swift test` includes both groups. Keep every [CI filter](../.github/workflows/ci.yml)
and [release filter](LOCAL_DEV.md) nonempty when pruning.

### 6.3 Build caching and timing in CI

CI enables incremental file hashing. Toolchain, manifest, lockfile or workflow changes
can make the first build cold. Only main saves the cache. Subsequent test invocations use
`--skip-build`. Compare execution separately from compilation, dependency fetch and runner wait.

## 7. Review the evidence

Use coverage to find paths to inspect. A covered line can lack a useful assertion. For a
large prune, list proposed removals before editing, inspect failure history and identify
the retained guard or the lower-priority risk you accept losing. Recheck test support,
fixtures, resource references and filters after deletion.

## 8. Test-intent map

For added, expanded or restored cases, record one row per risk in review notes.

| Risk | Production branch or seam | Nearest existing test | Unique mutant | Primary test |
| --- | --- | --- | --- | --- |
| What can go wrong? | Where can it happen? | Why does it pass? | Which plausible change exposes it? | Which check fails? |

For a new guard, show it fails on the fault and passes on clean code. Use a disposable
checkout for intentional faults. Apply one at a time and verify restoration. A compile error,
hang, empty filter or unrelated failure does not count. For a prune, compare old and new
tests on the same faults. Report which cases you added after seeing a gap.

## 9. Recover a deleted test

1. Search by the affected symbol or a distinctive input with
   `git log -p -G 'symbol|input' -- Tests`. This also finds a removed parameter row or
   assertion in a surviving test. If you know the name, try
   `git log -S 'func testName(' -- Tests`. Inspect the last version with
   `git show <deletion>^:<path>`.
2. Reproduce the reported failure on the unfixed revision in a disposable checkout.
   Confirm the relevant existing tests pass there. If one already fails for this reason,
   keep that guard and investigate why it did not prevent the release.
3. Restore the smallest useful input and assertion at today's public boundary. Include
   only the setup it needs. Prefer an existing test over restoring an entire file.
4. Show the restored check fails for the reported reason before the fix and passes after
   it. Record the bug, revision, test name and time cost. Keep it only if it passes §1.

### 9.1 Pre-commit redundancy pass

For each candidate, check reachability, user impact, the nearest test and the exact fault.
Remove duplicates across layers, parameter rows and helpers. Check [the time budgets](#5-time-budgets).
Cross-cutting test changes need an independent review of value and redundancy. Use a separate
reviewer when available, otherwise read the diff again from scratch.

Run the [repository checks](../CONTRIBUTING.md#development-setup) even when no new test is needed.
