## What changed and why

<!-- Describe the problem and resulting behavior. Include a before/after example if useful. -->

## Related issue

<!-- Link the issue with the agreed approach. Trivial fixes can skip an issue; say why. -->

## Validation

<!--
List the checks you ran and their results. Explain any checks you did not run.
For Swift changes: scripts/lint.sh, then swift build, then swift test.
For documentation-only changes: check affected links, examples, and template syntax as applicable.

For added, expanded or restored cases, include or link the test-intent map from docs/TESTING.md.
Risk | Production branch or seam | Nearest existing test | Unique mutant | Primary test
For deletions, name the remaining guard or the risk you chose to drop.
Report budget changes and the redundancy pass. Cross-cutting test changes need an
independent review of test value and redundancy.
-->

## Checklist

<!-- Check applicable items; mark others N/A with a short reason. -->

- [ ] I followed [CONTRIBUTING.md](https://github.com/ivan-magda/swift-claw/blob/main/CONTRIBUTING.md) and the [Code of Conduct](https://github.com/ivan-magda/swift-claw/blob/main/CODE_OF_CONDUCT.md).
- [ ] I checked [the testing rules](https://github.com/ivan-magda/swift-claw/blob/main/docs/TESTING.md) and added a test only for a missing critical guard.
- [ ] Architecture or contract changes are reflected in [docs/ARCHITECTURE.md](https://github.com/ivan-magda/swift-claw/blob/main/docs/ARCHITECTURE.md).
- [ ] User-visible changes are reflected in every affected public guide (README, Getting Started, Install, Customization, and deploy).

<!-- Report vulnerabilities privately using SECURITY.md. Remove credentials and private data from the diff, logs, and screenshots. -->
