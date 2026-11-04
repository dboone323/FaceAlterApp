# FaceAlterApp loop rules (Antigravity)

The full rules live in the repo-root `AGENTS.md`, referenced here:

@../../AGENTS.md

Core rules, in force even if the reference is not followed:

- Canonical gate: `make ci` (SwiftLint, build, full suite, coverage
  >= 88%). Gates run SOLO — check for running builds/gates first (any
  project) and wait. Save the full gate output to a log file and report
  totals from the log. Zero Swift compiler warnings is the bar.
- Never skip the gate, and never skip, gate, or weaken a test to force a
  green run.
- Every task and issue is typed: [Goal], [Problem], or [Feature], with an
  objective and done criteria. Problems need red/green proof plus a
  regression test. Features must be verified in the real app UI.
- Swift 6: capture only Sendable values across closure boundaries; Vision
  `perform` in `Task.detached`; publish on the main actor. `AppLogger`
  lives in `FaceAlterAppApp.swift`. `FaceTrackingSession.ingest` has no
  throttle/drop gate — issue #5, Daniel's decision; do not add one
  unprompted.
- Branch per task (`feat/`, `fix/`, `chore/` + slug). PR on the first
  commit; update the same PR afterwards. Never merge a PR except under
  Daniel's explicit scoped grant.
- A failure or out-of-scope problem becomes a GitHub issue (one per
  distinct failure signature, evidence + log excerpt required). Lint
  warnings roll into the standing tech-debt issue.
- No secrets in code, issues, PRs, or chat. No archiving, signing, or
  publishing.
- Verify from files, logs, and the running app — never from summaries.
