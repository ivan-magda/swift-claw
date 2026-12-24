# Releasing

Derived on 2026-12-24 from [release.yml](../../.github/workflows/release.yml), earlier releases
and the v0.16.7 release. The workflow is authoritative; recheck it before relying on these notes.
Pushing a release tag needs the maintainer's authorization for that release
([Collaboration](collaboration.md#git-and-publication)).

## Choose the commit and version

- Run `git fetch origin --tags` and release the tip of `origin/main`. Local `main` may be behind.
- Read `git log` and `git diff` from the last tag. PR titles alone can hide a behavior change in a
  formatting PR, or make a formatting PR look like one.
- CI must be green on the exact commit, macOS and Linux both: the release workflow builds but runs
  no tests. A cancelled `test-macos` can mean GitHub never assigned a runner; read the job
  annotation before calling it a test failure.
- While the project is at 0.x, past releases used a minor for a new feature or setting (v0.15.0,
  v0.16.0) and a patch for fixes, price refreshes and dependency updates (v0.16.3, v0.16.4).

## Tag

- There is no version file to bump. The workflow stamps `ClawdVersion.swift` from the tag name.
- Create a signed annotated tag on the explicit SHA, with the version as its message, and push
  only that tag: `git tag -s vX.Y.Z -m "vX.Y.Z" <sha>`, `git verify-tag vX.Y.Z`,
  `git push origin refs/tags/vX.Y.Z`.
- The tag push starts the workflow, which creates the GitHub release itself. Do not run
  `gh release create` by hand. A hyphen in the tag (`v1.0.0-rc.1`) makes it a prerelease.
- Recent runs took 8 to 12 minutes. Nothing is published until both binaries build.
- If `macos-binary` is cancelled with "The job was not acquired by Runner", GitHub never assigned a
  runner and `publish` is skipped. Run `gh run rerun <run-id> --failed`, which keeps the finished
  Linux build. Do not move the tag or create a new one. This happened on v0.16.7.

## Release notes and final check

- The workflow publishes generated notes. Most recent releases then replaced them with written
  notes through `gh release edit vX.Y.Z --notes-file <file>`.
- Written notes open with one or two sentences on what changed for the user, then short sections
  such as Pricing or Dependencies with PR links. Say whether configuration or the database schema
  changes, and end with the Full Changelog compare link.
- For a price refresh, compare the keys and values of `Sources/ClawLLM/Pricing/Prices.json` at the
  two tags and report models added, repriced and removed. Name one removed model and point to the
  `spend.primary_price` and `spend.fallback_price` rows of `clawd doctor`.
- Confirm the release is marked Latest and has all eight assets: both binaries, `SHA256SUMS`,
  `install.sh`, `clawd.env.example`, `run-clawd.sh` and the systemd and launchd service files.
  Download them, check `SHA256SUMS`, and run `gh attestation verify` on the binaries and the
  manifest.
